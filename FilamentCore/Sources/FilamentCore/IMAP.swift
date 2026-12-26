import Foundation

/// The connection an IMAP session talks over. The app supplies TLS; tests supply a script.
public protocol MailConnection: Sendable {
    func send(_ data: Data) async throws
    /// Returns at least one byte, or throws once the connection has closed.
    func receive() async throws -> Data
    func close() async
}

public enum MailError: Error, Equatable {
    case signInRefused
    case closed
    case server(String)
}

/// Reads mail over IMAP. It opens mailboxes with EXAMINE and fetches with PEEK, so nothing is changed or marked as read.
public actor IMAPSession {
    private let connection: MailConnection
    private var buffer = Data()
    private var tag = 0

    public init(connection: MailConnection) { self.connection = connection }

    public func signIn(user: String, password: String) async throws {
        let greeting = try await line()
        guard greeting.text.hasPrefix("* OK") else { throw MailError.server(greeting.text) }
        do { _ = try await command("LOGIN \(try quoted(user)) \(try quoted(password))") }
        catch MailError.server { throw MailError.signInRefused }
    }

    /// Returns false when the account has no mailbox with this name.
    public func open(_ mailbox: String) async throws -> Bool {
        do { _ = try await command("EXAMINE \(try quoted(mailbox))"); return true }
        catch MailError.server { return false }
    }

    public func search(_ criteria: String) async throws -> [Int] {
        try await command("UID SEARCH \(criteria)").flatMap { line in
            line.text.hasPrefix("* SEARCH") ? line.text.split(separator: " ").compactMap { Int($0) } : []
        }
    }

    public func message(uid: Int) async throws -> Data? {
        try await command("UID FETCH \(uid) (BODY.PEEK[]<0.\(IMAPSession.largestRead)>)").first { $0.text.contains("FETCH") && $0.literal != nil }?.literal
    }

    /// Order emails are far smaller than this. It stops a scan from downloading attachments.
    static let largestRead = 600_000

    /// The mailboxes worth searching: the one that holds everything if the account has it, otherwise the inbox and the archive.
    public func mailboxesToSearch() async throws -> [String] {
        let boxes = try await command("LIST \"\" \"*\"").compactMap { line -> (flags: String, name: String)? in
            guard let match = line.text.firstMatch(#"(?i)^\* LIST \(([^)]*)\) (?:"[^"]*"|NIL) (.+)$"#) else { return nil }
            var name = match[2]
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count > 1 {
                name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
            }
            return (match[1].lowercased(), name)
        }
        if let everything = boxes.first(where: { $0.flags.contains("\\all") }) { return [everything.name] }
        return ["INBOX"] + boxes.filter { $0.flags.contains("\\archive") || $0.name.lowercased() == "archive" }.map(\.name)
    }

    public func signOut() async {
        _ = try? await command("LOGOUT")
        await connection.close()
    }

    // MARK: Protocol

    struct Line { var text: String; var literal: Data? }

    private func quoted(_ text: String) throws -> String {
        guard !text.contains(where: \.isNewline) else { throw MailError.signInRefused }
        return "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func command(_ text: String) async throws -> [Line] {
        tag += 1
        let name = "A\(tag)"
        try await connection.send(Data("\(name) \(text)\r\n".utf8))
        var lines: [Line] = []
        while true {
            let next = try await line()
            guard next.text.hasPrefix(name + " ") else { lines.append(next); continue }
            guard next.text.hasPrefix(name + " OK") else { throw MailError.server(String(next.text.dropFirst(name.count + 1))) }
            return lines
        }
    }

    /// One response line. A `{123}` at the end means 123 bytes of data follow, then the rest of the line.
    private func line() async throws -> Line {
        var result = Line(text: "")
        while true {
            let text = String(decoding: try await bytes(throughNewline: true, count: 0), as: UTF8.self).trimmingCharacters(in: .newlines)
            result.text += text
            guard let size = text.firstMatch(#"\{(\d+)\}$"#).flatMap({ Int($0[1]) }) else { return result }
            let literal = try await bytes(throughNewline: false, count: size)
            if result.literal == nil { result.literal = literal }
        }
    }

    private func bytes(throughNewline: Bool, count: Int) async throws -> Data {
        var searched = 0
        while true {
            if throughNewline {
                if let newline = buffer[(buffer.startIndex + searched)...].firstIndex(of: 10) { return take(newline - buffer.startIndex + 1) }
                searched = buffer.count
            } else if buffer.count >= count { return take(count) }
            buffer.append(try await connection.receive())
        }
    }

    private func take(_ count: Int) -> Data {
        let taken = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return taken
    }
}

public enum MailProvider: String, Codable, CaseIterable, Sendable {
    case gmail, icloud

    public var host: String { self == .gmail ? "imap.gmail.com" : "imap.mail.me.com" }

    /// The app password as the provider expects it, or nil unless all 16 letters are there.
    /// Google shows it as four groups with spaces, Apple as four groups with dashes.
    public func appPassword(from typed: String) -> String? {
        let letters = Self.passwordLetters(in: typed)
        guard letters.count == 16, letters.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        guard self == .icloud else { return letters }
        return stride(from: 0, to: 16, by: 4).map { letters.dropFirst($0).prefix(4) }.joined(separator: "-")
    }

    public static func passwordLetters(in typed: String) -> String {
        typed.lowercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    /// Each search is narrow, so most of the mailbox is never read.
    func searches(since date: Date) -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "d-MMM-yyyy"
        let since = "SINCE \(formatter.string(from: date)) "
        guard self == .gmail else {
            return [
                "FROM \"bambulab.com\"",
                "FROM \"amazon.com\" TEXT \"filament\"",
                "FROM \"amazon.com\" TEXT \"3D Printing Supplies\"",
                "SUBJECT \"order\" TEXT \"filament\"",
            ].map { since + $0 }
        }
        // Gmail accepts its own search syntax over IMAP.
        return [
            "from:bambulab.com subject:(confirmed OR shipment OR delivered OR cancelled OR refund)",
            "from:amazon.com (filament OR \"3D Printing Supplies\")",
            "filament subject:(order OR shipped OR shipment OR delivered OR receipt) -category:promotions",
        ].map { since + "X-GM-RAW \"" + $0.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    }
}

/// Finds the order emails in one mailbox account and reads them.
public enum MailScan {
    public static func run(
        provider: MailProvider, user: String, password: String, since: Date, connection: MailConnection,
        reader: OrderEmailReader = OrderEmailReader(), progress: @Sendable (_ read: Int, _ total: Int) async -> Void = { _, _ in }
    ) async throws -> [EmailFindings] {
        let session = IMAPSession(connection: connection)
        do {
            try await session.signIn(user: user, password: password)
            var emails: [OrderEmail] = []
            for mailbox in try await session.mailboxesToSearch() {
                guard try await session.open(mailbox) else { continue }
                var ids: Set<Int> = []
                for search in provider.searches(since: since) { ids.formUnion(try await session.search(search)) }
                for (index, id) in ids.sorted().enumerated() {
                    try Task.checkCancellation()
                    await progress(index, ids.count)
                    if let raw = try await session.message(uid: id), let email = MailMessage.parse(raw) { emails.append(email) }
                }
            }
            await session.signOut()
            // Oldest first, so a cancellation comes after the order it cancels.
            return emails.sorted { $0.date < $1.date }.map(reader.read).filter { !$0.isEmpty }
        } catch {
            await connection.close()
            throw error
        }
    }
}
