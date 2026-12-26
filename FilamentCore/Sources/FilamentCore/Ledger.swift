import Foundation

/// Everything bought, plus what the person has said about it. The shelf is worked out from this.
public struct Ledger: Codable, Equatable, Sendable {
    public private(set) var purchases: [Purchase] = []
    public private(set) var questions: [OrderQuestion] = []
    /// Questions already settled and purchases turned down, so a later scan does not bring them back.
    private var settled: Set<String> = []
    /// For an order line whose email gave no color: the purchases its rolls turned out to be.
    private var named: [String: [String]] = [:]
    /// Rolls used up, by filament.
    private var used: [String: Int] = [:]
    /// Percent left on the open roll, by filament. Missing until the person sets it.
    private var left: [String: Int] = [:]

    public init() {}

    // MARK: Emails

    /// Adds what one email says. Safe to call again with the same email.
    @discardableResult
    public mutating func apply(_ findings: EmailFindings) -> [Purchase] {
        var added: [Purchase] = []
        for email in findings.purchases where !settled.contains(email.id) {
            var purchase = email
            if let known = named[purchase.id] {
                for at in purchases.indices where known.contains(purchases[at].id) { purchases[at].advance(to: purchase.status) }
                purchase.quantity -= known.count
                guard purchase.quantity > 0 else { continue }
            }
            if let at = purchases.firstIndex(where: { $0.id == purchase.id }) {
                // A confirmation has the full quantity. Shipping emails can cover part of an order.
                purchases[at].quantity = findings.isStatusUpdate ? purchases[at].quantity : max(purchases[at].quantity, purchase.quantity)
                purchases[at].advance(to: purchase.status)
                purchases[at].date = min(purchases[at].date, purchase.date)
            } else if let at = importedMatch(for: purchase) {
                purchases[at].orderNumber = purchase.orderNumber
                purchases[at].advance(to: purchase.status)
            } else if purchase.status != .cancelled {
                purchases.append(purchase)
                added.append(purchase)
            }
        }
        for question in findings.questions where !settled.contains(question.id) && !questions.contains(where: { $0.id == question.id || ($0.orderNumber != nil && $0.orderNumber == question.orderNumber) }) {
            questions.append(question)
        }
        return added
    }

    /// An imported purchase has no order number, so the first email about the same order claims it.
    private func importedMatch(for purchase: Purchase) -> Int? {
        purchases.firstIndex {
            $0.orderNumber == nil && $0.store == purchase.store && $0.filament.key == purchase.filament.key
                && purchase.date.timeIntervalSince($0.date) > -2 * 86_400 && purchase.date.timeIntervalSince($0.date) < 30 * 86_400
        }
    }

    // MARK: By hand

    /// Takes out something a scan got wrong, and keeps later scans from adding it again.
    public mutating func reject(_ purchase: Purchase) {
        settled.insert(purchase.id)
        purchases.removeAll { $0.id == purchase.id }
    }

    public mutating func add(_ filament: Filament, rolls: Int = 1, gramsEach: Int = 1000, on date: Date) {
        let purchase = Purchase(filament: filament, quantity: rolls, gramsEach: gramsEach, store: "Added by hand", date: date, status: .delivered)
        if let at = purchases.firstIndex(where: { $0.id == purchase.id }) { purchases[at].quantity += rolls }
        else { purchases.append(purchase) }
    }

    /// Says what one roll of an unknown color turned out to be.
    public mutating func nameColor(ofPurchase id: String, as filament: Filament) {
        guard let at = purchases.firstIndex(where: { $0.id == id }), purchases[at].needsColor else { return }
        var roll = purchases[at]
        roll.filament = filament
        roll.quantity = 1
        named[id, default: []].append(roll.id)
        purchases[at].quantity -= 1
        if purchases[at].quantity == 0 { purchases.remove(at: at) }
        if let same = purchases.firstIndex(where: { $0.id == roll.id }) { purchases[same].quantity += 1 }
        else { purchases.append(roll) }
    }

    public mutating func settle(_ question: OrderQuestion) {
        settled.insert(question.id)
        questions.removeAll { $0.id == question.id }
    }

    public mutating func setLeft(_ percent: Int?, for filament: Filament) { left[filament.key] = percent.map { min(100, max(0, $0)) } }

    public mutating func markArrived(_ filament: Filament) {
        for at in purchases.indices where purchases[at].filament.key == filament.key && [.ordered, .shipped].contains(purchases[at].status) { purchases[at].status = .delivered }
    }

    public mutating func useUpRoll(of filament: Filament) {
        guard let item = shelf.first(where: { $0.id == filament.key }), item.rolls > 0 else { return }
        used[filament.key, default: 0] += 1
        left[filament.key] = nil
    }

    // MARK: Shelf

    public struct Item: Identifiable, Hashable, Sendable {
        public var filament: Filament
        public var rolls: Int
        public var gramsEach: Int
        public var percentLeft: Int?
        public var purchases: [Purchase]
        public var id: String { filament.key }
        public var isLow: Bool { rolls == 1 && (percentLeft ?? 100) < 20 }
    }

    public static let arrivalLimit: TimeInterval = 45 * 86_400

    /// Rolls the person has. An order with no delivery email counts once it is old enough to have arrived.
    public func shelf(asOf now: Date) -> [Item] {
        items(purchases.filter { $0.status == .delivered || ([.ordered, .shipped].contains($0.status) && now.timeIntervalSince($0.date) > Ledger.arrivalLimit) }) { used[$0, default: 0] }
    }

    public var shelf: [Item] { shelf(asOf: Date()) }

    public func onTheWay(asOf now: Date) -> [Item] {
        items(purchases.filter { [.ordered, .shipped].contains($0.status) && now.timeIntervalSince($0.date) <= Ledger.arrivalLimit }) { _ in 0 }
    }

    public var onTheWay: [Item] { onTheWay(asOf: Date()) }

    private func items(_ purchases: [Purchase], minus used: (String) -> Int) -> [Item] {
        var order: [String] = []
        var grouped: [String: [Purchase]] = [:]
        for purchase in purchases {
            if grouped[purchase.filament.key] == nil { order.append(purchase.filament.key) }
            grouped[purchase.filament.key, default: []].append(purchase)
        }
        return order.compactMap { key in
            let group = grouped[key]!.sorted { $0.date < $1.date }
            let rolls = group.reduce(0) { $0 + $1.quantity } - used(key)
            guard rolls > 0 else { return nil }
            return Item(filament: group[0].filament, rolls: rolls, gramsEach: group[0].gramsEach, percentLeft: left[key], purchases: group)
        }
    }
}

extension Purchase {
    /// Emails can arrive out of order, so a status never moves backwards.
    mutating func advance(to next: OrderStatus) {
        if next.rank > status.rank { status = next }
    }
}

// MARK: - Importing an inventory file

public struct InventoryFile: Decodable {
    struct Record: Decodable {
        var brand: String
        var material: String
        var finish: String
        var color: String
        var color_code: String
        var hex: String
        var quantity: Int
        var kg_each: Double
        var store: String
        var order_date: String
        var status: String
    }

    struct Unidentified: Decodable {
        var store: String
        var order_date: String
        var note: String
    }

    var purchases: [Record]
    var unidentified: [Unidentified]?
}

extension Ledger {
    /// Loads an inventory file into an empty or existing ledger. Records already present are left alone.
    /// Returns the number of rolls added.
    public mutating func importInventory(_ data: Data, catalog: ColorCatalog = .bambu) throws -> Int {
        let file = try JSONDecoder().decode(InventoryFile.self, from: data)
        let days = DateFormatter()
        days.locale = Locale(identifier: "en_US_POSIX")
        days.timeZone = TimeZone(identifier: "UTC")
        days.dateFormat = "yyyy-MM-dd"
        var incoming: [Purchase] = []
        for record in file.purchases {
            guard let date = days.date(from: record.order_date) else { throw CocoaError(.formatting) }
            let color = record.color.lowercased().hasPrefix("unknown") ? "" : record.color
            let filament = catalog.entry(code: record.color_code)?.filament
                ?? Filament(brand: record.brand, material: record.material, finish: record.finish, color: color, hexes: record.hex.isEmpty ? ColorCatalog.approximateHexes(for: color) : [record.hex])
            let status: OrderStatus = record.status == "delivered" ? .delivered : record.status.hasPrefix("cancel") ? .cancelled : record.status.hasPrefix("shipped") ? .shipped : .ordered
            let purchase = Purchase(filament: filament, quantity: record.quantity, gramsEach: Int((record.kg_each * 1000).rounded()), store: record.store, date: date, status: status)
            if let at = incoming.firstIndex(where: { $0.id == purchase.id }) { incoming[at].quantity += purchase.quantity }
            else { incoming.append(purchase) }
        }
        let fresh = incoming.filter { new in
            !purchases.contains { $0.store == new.store && $0.filament.key == new.filament.key && abs($0.date.timeIntervalSince(new.date)) < 2 * 86_400 }
        }
        purchases += fresh
        for item in file.unidentified ?? [] {
            guard let date = days.date(from: item.order_date) else { continue }
            let question = OrderQuestion(store: item.store, orderNumber: nil, date: date, text: "3D Printing Supplies")
            if !settled.contains(question.id), !questions.contains(where: { $0.id == question.id }) { questions.append(question) }
        }
        return fresh.reduce(0) { $0 + $1.quantity }
    }
}
