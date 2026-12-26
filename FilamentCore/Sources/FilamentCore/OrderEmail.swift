import Foundation

public struct OrderEmail: Sendable {
    public var from: String
    public var subject: String
    public var date: Date
    public var text: String
    /// The text of the HTML version, when there is one.
    public var html: String?

    public init(from: String, subject: String, date: Date, text: String, html: String? = nil) {
        self.from = from
        self.subject = subject
        self.date = date
        self.text = text
        self.html = html
    }

    /// The bare address, without the display name.
    var address: String {
        let raw = from.lowercased()
        if let open = raw.lastIndex(of: "<"), let close = raw.lastIndex(of: ">"), open < close {
            return raw[raw.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    var domain: String { address.split(separator: "@").last.map(String.init) ?? "" }

    func isFrom(_ host: String) -> Bool { domain == host || domain.hasSuffix("." + host) }
}

/// What one email says. The ledger combines several emails about the same order.
public struct EmailFindings: Equatable, Sendable {
    public var purchases: [Purchase] = []
    public var questions: [OrderQuestion] = []
    /// Shipping emails only move an order along. Their quantities can cover part of an order.
    public var isStatusUpdate = false
    public var isEmpty: Bool { purchases.isEmpty && questions.isEmpty }
}

public struct OrderEmailReader: Sendable {
    let catalog: ColorCatalog

    public init(catalog: ColorCatalog = .bambu) { self.catalog = catalog }

    public func read(_ email: OrderEmail) -> EmailFindings {
        let findings = readText(email)
        // Some shops send a plain version that only says to open the email in a browser.
        guard findings.purchases.isEmpty, let html = email.html else { return findings }
        var other = email
        other.text = html
        let better = readText(other)
        return better.isEmpty ? findings : better
    }

    private func readText(_ email: OrderEmail) -> EmailFindings {
        if email.isFrom("email.bambulab.com") { return EmailFindings() }
        if email.isFrom("bambulab.com") { return readBambu(email) }
        if email.isFrom("amazon.com") { return readAmazon(email) }
        return readOtherShop(email)
    }

    // MARK: Bambu Lab

    private func readBambu(_ email: OrderEmail) -> EmailFindings {
        let subject = email.subject.lowercased()
        let status: OrderStatus
        if subject.contains("cancel") || subject.contains("refund") { status = .cancelled }
        else if subject.contains("deliver") { status = .delivered }
        else if subject.contains("shipment") || subject.contains("on the way") { status = .shipped }
        else if subject.contains("confirm") { status = .ordered }
        else { return EmailFindings() }

        let order = (email.subject + "\n" + email.text).firstMatch(#"(?i)\border\s*(?:number|no\.?)?\s*:?\s*#?\s*([a-z0-9-]*\d[a-z0-9-]{4,})"#)?[1]
        let found = coded(in: email.text) + mysteryRolls(in: email.text)
        return EmailFindings(
            purchases: merged(found).map {
                Purchase(filament: $0.filament, quantity: $0.quantity, gramsEach: $0.grams, store: "Bambu Lab", orderNumber: order, date: email.date, status: status)
            },
            isStatusUpdate: status != .ordered
        )
    }

    /// Lines such as `PLA Matte x 4 Matte Charcoal (11101) / Refill / 1kg`.
    private func coded(in text: String) -> [Found] {
        text.matches(#"(?i)((?:PLA|PETG|PET|ABS|ASA|TPU|PC|PAHT|PA6|PPA|PPS|PVA|Support)\b[^\n()×/]{0,24}?)\s+[x×]\s*(\d+)\s+([^()\n]{2,48}?)\s*\((\d{5})\)([^\n]{0,60}(?:\n\s*/[^\n]{0,40}){0,2})"#).map { match in
            Found(filament: bambu(code: match[4], line: match[1], color: match[3]), quantity: Int(match[2]) ?? 1, grams: grams(in: match[5]) ?? 1000)
        }
    }

    private func mysteryRolls(in text: String) -> [Found] {
        guard text.range(of: "mystery box", options: .caseInsensitive) != nil else { return [] }
        let boxes = text.matches(#"(?is)mystery box.{0,160}?(\d+(?:\.\d+)?)\s*kg\s*[*×x]\s*(\d+)"#)
        return boxes.map { match in
            Found(filament: Filament(brand: "Bambu Lab", material: "PLA", color: ""), quantity: Int(match[2]) ?? 1, grams: Int((Double(match[1]) ?? 1) * 1000))
        }
    }

    private func bambu(code: String, line: String, color: String) -> Filament {
        if let entry = catalog.entry(code: code) { return entry.filament }
        let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
        let finish = parts.count > 1 ? parts[1] : ""
        var name = color.trimmingCharacters(in: .whitespaces)
        if !finish.isEmpty, name.lowercased().hasPrefix(finish.lowercased() + " ") { name = String(name.dropFirst(finish.count + 1)) }
        return Filament(brand: "Bambu Lab", material: parts.first ?? line, finish: finish, color: name, code: code)
    }

    // MARK: Amazon

    private func readAmazon(_ email: OrderEmail) -> EmailFindings {
        let sender = email.address.split(separator: "@").first.map(String.init) ?? ""
        if sender.hasPrefix("store-news") { return EmailFindings() }
        let subject = email.subject.lowercased()
        let status: OrderStatus
        if subject.contains("cancel") || subject.contains("refund") || sender.hasPrefix("return") || sender.hasPrefix("payments-messages") { status = .cancelled }
        else if subject.contains("review") || subject.contains("feedback") { return EmailFindings() }
        else if subject.contains("delivered") { status = .delivered }
        else if sender.hasPrefix("shipment-tracking") || subject.contains("shipped") || subject.contains("out for delivery") { status = .shipped }
        else if sender.hasPrefix("auto-confirm") || subject.contains("order") { status = .ordered }
        else { return EmailFindings() }

        var findings = EmailFindings(isStatusUpdate: status == .cancelled)
        let lines = email.text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let number = #"\b\d{3}-\d{7}-\d{7}\b"#
        // One email can cover two orders, so each item belongs to the last order number above it.
        var order = (email.subject + "\n" + email.text).firstMatch(number)?[0]
        var byOrder: [(order: String?, found: Found)] = []
        for (index, line) in lines.enumerated() {
            if let next = line.firstMatch(number)?[0] { order = next }
            if let match = line.firstMatch(#"(?i)^\W*(\d+)?\s*(3D Printing Supplies)\b"#) {
                findings.questions.append(OrderQuestion(store: "Amazon", orderNumber: order, date: email.date, text: match[2]))
                continue
            }
            let title = line.replacingOccurrences(of: #"^[*•\-]\s*"#, with: "", options: .regularExpression)
            let rolls = FilamentTitle.parse(title)
            guard !rolls.isEmpty else { continue }
            let quantity = lines.dropFirst(index + 1).prefix(3).lazy.compactMap { $0.firstMatch(#"(?i)^(?:Quantity|Qty)\s*:?\s*(\d+)"#)?[1] }.first.flatMap { Int($0) } ?? 1
            byOrder += rolls.map { (order, Found(filament: $0.filament, quantity: $0.quantity * quantity, grams: $0.grams)) }
        }
        for order in byOrder.map(\.order).uniqued() {
            findings.purchases += merged(byOrder.filter { $0.order == order }.map(\.found)).map {
                Purchase(filament: $0.filament, quantity: $0.quantity, gramsEach: $0.grams, store: "Amazon", orderNumber: order, date: email.date, status: status)
            }
        }
        if status == .cancelled { findings.questions = [] }
        return findings
    }

    // MARK: Other shops

    private func readOtherShop(_ email: OrderEmail) -> EmailFindings {
        let subject = email.subject.lowercased()
        guard subject.firstMatch(#"\b(order|receipt|purchase|shipped|shipment|delivered|on the way|cancell?ed|refund)"#) != nil,
              let order = (email.subject + "\n" + email.text).firstMatch(#"(?i)\border\s*(?:number|no\.?)?\s*:?\s*#?\s*([a-z0-9-]*\d[a-z0-9-]{2,})"#)?[1]
        else { return EmailFindings() }
        let status: OrderStatus
        if subject.contains("cancel") || subject.contains("refund") { status = .cancelled }
        else if subject.contains("delivered") { status = .delivered }
        else if subject.contains("shipped") || subject.contains("shipment") || subject.contains("on the way") { status = .shipped }
        else { status = .ordered }

        let lines = email.text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var found: [Found] = []
        for (index, line) in lines.enumerated() {
            guard line.count < 250, line.range(of: "filament", options: .caseInsensitive) != nil else { continue }
            let quantity = line.firstMatch(#"[x×]\s*(\d+)\s*$"#).flatMap { Int($0[1]) } ?? 1
            // A common shop layout puts the color on the next line: `Pumpkin Orange (10301) / With spool`.
            if index + 1 < lines.count, let next = lines[index + 1].firstMatch(#"^([^()/]{2,48}?)\s*\((\d{5})\)"#), catalog.entry(code: next[2]) != nil {
                found.append(Found(filament: bambu(code: next[2], line: "", color: next[1]), quantity: quantity, grams: grams(in: line) ?? 1000))
                continue
            }
            var rolls = FilamentTitle.parse(line)
            if rolls.count == 1, rolls[0].filament.color.isEmpty, index + 1 < lines.count, let color = FilamentTitle.color(in: lines[index + 1].components(separatedBy: " / ")[0]) {
                rolls[0].filament.color = color
                rolls[0].filament.hexes = ColorCatalog.approximateHexes(for: color)
            }
            found += rolls.map { Found(filament: $0.filament, quantity: $0.quantity * quantity, grams: $0.grams) }
        }
        let store = shopName(email)
        return EmailFindings(
            purchases: merged(found).map {
                Purchase(filament: $0.filament, quantity: $0.quantity, gramsEach: $0.grams, store: store, orderNumber: order, date: email.date, status: status)
            },
            isStatusUpdate: status != .ordered
        )
    }

    private func shopName(_ email: OrderEmail) -> String {
        if let open = email.from.firstIndex(of: "<") {
            let name = email.from[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            if !name.isEmpty { return name }
        }
        return email.domain
    }

    private func merged(_ found: [Found]) -> [Found] {
        var result: [Found] = []
        for item in found {
            if let at = result.firstIndex(where: { $0.filament.key == item.filament.key && $0.grams == item.grams }) { result[at].quantity += item.quantity }
            else { result.append(item) }
        }
        return result
    }
}

struct Found: Equatable {
    var filament: Filament
    var quantity: Int
    var grams: Int
}

func grams(in text: String) -> Int? {
    guard let match = text.firstMatch(#"(?i)(\d+(?:\.\d+)?)\s*(kg|g|grams?)\b"#), let amount = Double(match[1]) else { return nil }
    return Int((match[2].lowercased() == "kg" ? amount * 1000 : amount).rounded())
}

extension String {
    /// The whole match, then each group. A group that did not take part is empty.
    func matches(_ pattern: String) -> [[String]] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: self, range: NSRange(startIndex..., in: self)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: self).map { String(self[$0]) } ?? "" }
        }
    }

    func firstMatch(_ pattern: String) -> [String]? { matches(pattern).first }
}

extension Array where Element: Equatable {
    func uniqued() -> [Element] { reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
}
