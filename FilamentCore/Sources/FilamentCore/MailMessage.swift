import Foundation

/// Turns a raw email into the plain text the order reader works on.
public enum MailMessage {
    public static func parse(_ raw: Data) -> OrderEmail? {
        let part = Part(raw)
        guard let from = part.headers["from"] else { return nil }
        return OrderEmail(
            from: decodeWords(from),
            subject: decodeWords(part.headers["subject"] ?? ""),
            date: part.headers["date"].flatMap(date) ?? Date(timeIntervalSince1970: 0),
            text: part.text(html: false, depth: 0) ?? "",
            html: part.text(html: true, depth: 0)
        )
    }

    struct Part {
        var headers: [String: String] = [:]
        var body = Data()

        init(_ raw: Data) {
            let bytes = [UInt8](raw)
            var index = 0
            var lastName: String?
            while index < bytes.count {
                var end = index
                while end < bytes.count, bytes[end] != 10 { end += 1 }
                var line = bytes[index..<end]
                if line.last == 13 { line.removeLast() }
                index = min(end + 1, bytes.count)
                if line.isEmpty { break }
                let text = String(decoding: line, as: UTF8.self)
                if text.first == " " || text.first == "\t" {
                    if let lastName { headers[lastName]! += " " + text.trimmingCharacters(in: .whitespaces) }
                } else if let colon = text.firstIndex(of: ":") {
                    let name = text[..<colon].lowercased()
                    lastName = headers[name] == nil ? name : nil
                    if lastName != nil { headers[name] = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces) }
                }
            }
            body = Data(bytes[index...])
        }

        var type: String { (headers["content-type"] ?? "text/plain").lowercased() }

        func parameter(_ name: String) -> String? {
            guard let header = headers["content-type"] else { return nil }
            let match = header.firstMatch("(?i)\(name)\\s*=\\s*(?:\"([^\"]*)\"|([^;\\s]+))")
            return match.map { $0[1].isEmpty ? $0[2] : $0[1] }
        }

        /// The readable text from either the plain or the HTML version of the message.
        func text(html: Bool, depth: Int) -> String? {
            guard depth < 8, headers["content-disposition"]?.lowercased().hasPrefix("attachment") != true else { return nil }
            if type.hasPrefix("multipart/"), let boundary = parameter("boundary") {
                let texts = split(boundary).compactMap { $0.text(html: html, depth: depth + 1) }
                return texts.isEmpty ? nil : texts.joined(separator: "\n")
            }
            guard type.hasPrefix(html ? "text/html" : "text/plain") else { return nil }
            return html ? MailMessage.plainText(fromHTML: decoded) : decoded.replacingOccurrences(of: "\r\n", with: "\n")
        }

        private func split(_ boundary: String) -> [Part] {
            let marker = Data(("--" + boundary).utf8)
            var parts: [Part] = []
            var start: Data.Index?
            var search = body.startIndex
            while let found = body.range(of: marker, in: search..<body.endIndex) {
                if let start, start < found.lowerBound { parts.append(Part(Data(body[start..<found.lowerBound]))) }
                if body[found.upperBound...].starts(with: Data("--".utf8)) { return parts }
                guard let newline = body[found.upperBound...].firstIndex(of: 10) else { return parts }
                start = body.index(after: newline)
                search = start!
            }
            // The closing marker is missing when a message is cut short.
            if let start, start < body.endIndex { parts.append(Part(Data(body[start...]))) }
            return parts
        }

        private var decoded: String {
            let encoding = (headers["content-transfer-encoding"] ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            var data = body
            if encoding == "base64" { data = MailMessage.base64(body) }
            if encoding == "quoted-printable" { data = MailMessage.quotedPrintable(body) }
            return MailMessage.string(data, charset: parameter("charset"))
        }
    }

    static func string(_ data: Data, charset: String?) -> String {
        switch charset?.lowercased() {
        case "iso-8859-1", "latin1", "windows-1252", "cp1252":
            return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
        default:
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Decodes as much as it can, because a long message can be cut short.
    static func base64(_ data: Data) -> Data {
        let digits = data.filter { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 43 || $0 == 47 }
        let whole = digits.count % 4 == 1 ? digits.dropLast() : digits[...]
        return Data(base64Encoded: Data(whole) + Data(repeating: 61, count: (4 - whole.count % 4) % 4)) ?? Data()
    }

    static func quotedPrintable(_ data: Data, underscoreIsSpace: Bool = false) -> Data {
        let bytes = [UInt8](data)
        func hex(_ byte: UInt8) -> UInt8? { Character(UnicodeScalar(byte)).hexDigitValue.map(UInt8.init) }
        var out = Data(capacity: bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 61 {
                if i + 1 < bytes.count, bytes[i + 1] == 10 { i += 2; continue }
                if i + 2 < bytes.count, bytes[i + 1] == 13, bytes[i + 2] == 10 { i += 3; continue }
                if i + 2 < bytes.count, let high = hex(bytes[i + 1]), let low = hex(bytes[i + 2]) { out.append(high << 4 | low); i += 3; continue }
            }
            out.append(underscoreIsSpace && bytes[i] == 95 ? 32 : bytes[i])
            i += 1
        }
        return out
    }

    /// Decodes headers such as `=?UTF-8?B?...?=`.
    static func decodeWords(_ header: String) -> String {
        let joined = header.replacingOccurrences(of: #"(\?=)\s+(=\?)"#, with: "$1$2", options: .regularExpression)
        var result = joined
        for word in joined.matches(#"=\?([^?*]+)(?:\*[^?]*)?\?([bBqQ])\?([^?]*)\?="#) {
            let bytes = Data(word[3].utf8)
            let data = word[2].lowercased() == "b" ? base64(bytes) : quotedPrintable(bytes, underscoreIsSpace: true)
            if let range = result.range(of: word[0]) { result.replaceSubrange(range, with: string(data, charset: word[1])) }
        }
        return result
    }

    static func date(_ header: String) -> Date? {
        let clean = header.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^[A-Za-z]{3},\s*"#, with: "", options: .regularExpression)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: clean) { return date }
        }
        return nil
    }

    static func plainText(fromHTML html: String) -> String {
        var text = html
        func replace(_ pattern: String, _ with: String) { text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        replace(#"(?is)<(style|script|head|title)\b.*?</\1>"#, "")
        replace(#"(?s)<!--.*?-->"#, "")
        replace(#"\s+"#, " ")
        replace(#"(?i)<(br|/p|/div|/tr|/td|/th|/li|/h[1-6]|/table)\b[^>]*>"#, "\n")
        replace(#"<[^>]+>"#, "")
        for (entity, character) in ["&nbsp;": " ", "&times;": "×", "&quot;": "\"", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&ndash;": "–", "&mdash;": "—", "&zwnj;": "", "&amp;": "&"] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        for match in text.matches(#"&#(x[0-9a-fA-F]+|\d+);"#) {
            let value = match[1].hasPrefix("x") ? UInt32(match[1].dropFirst(), radix: 16) : UInt32(match[1])
            if let scalar = value.flatMap(UnicodeScalar.init) { text = text.replacingOccurrences(of: match[0], with: String(Character(scalar))) }
        }
        return text.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"[\s\x{00A0}\x{200B}\x{200C}]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
