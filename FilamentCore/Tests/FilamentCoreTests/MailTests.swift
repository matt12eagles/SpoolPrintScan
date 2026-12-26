import XCTest
@testable import FilamentCore

final class MailTests: XCTestCase {
    func testMultipartWithEncodedHeadersAndBody() throws {
        let raw = [
            "From: =?UTF-8?B?QmFtYnUgTGFi?= <noreply@bambulab.com>",
            "Subject: =?utf-8?Q?Order_US1234567?=", " =?utf-8?Q?_is_confirmed?=",
            "Date: Thu, 24 Dec 2026 09:15:00 -0500 (EST)",
            "Content-Type: multipart/alternative; boundary=\"b1\"", "",
            "--b1", "Content-Type: text/plain; charset=utf-8", "", "View in browser",
            "--b1", "Content-Type: text/html; charset=utf-8", "Content-Transfer-Encoding: quoted-printable", "",
            "<html><head><style>p{color:red}</style></head><body><table><tr><td>PLA Basic =C3=97 2 Hot P=",
            "ink (10204) / Refill / 1kg</td></tr><tr><td>PLA&nbsp;Basic x 1 Black (10101) / Refill / 1kg</td></tr></table></body></html>",
            "--b1--", "",
        ].joined(separator: "\r\n")
        let email = try XCTUnwrap(MailMessage.parse(Data(raw.utf8)))
        XCTAssertEqual(email.from, "Bambu Lab <noreply@bambulab.com>")
        XCTAssertEqual(email.subject, "Order US1234567 is confirmed")
        XCTAssertEqual(email.date, ISO8601DateFormatter().date(from: "2026-12-24T14:15:00Z"))
        XCTAssertEqual(email.html, "PLA Basic × 2 Hot Pink (10204) / Refill / 1kg\nPLA Basic x 1 Black (10101) / Refill / 1kg")
        let found = OrderEmailReader().read(email)
        XCTAssertEqual(found.purchases.map(\.quantity), [2, 1])
    }

    func testBase64Part() throws {
        let body = Data("PLA Basic x 1 Black (10101)".utf8).base64EncodedString()
        let raw = "From: a@b.example\nContent-Transfer-Encoding: base64\nContent-Type: text/plain\n\n\(body)\n"
        XCTAssertEqual(MailMessage.parse(Data(raw.utf8))?.text, "PLA Basic x 1 Black (10101)")
    }

    actor Script: MailConnection {
        var chunks: [Data]
        var sent: [String] = []
        var closed = false
        init(_ text: String, size: Int) {
            let data = Data(text.utf8)
            chunks = stride(from: 0, to: data.count, by: size).map { data[$0..<min($0 + size, data.count)] }
        }
        func send(_ data: Data) { sent.append(String(decoding: data, as: UTF8.self)) }
        func receive() throws -> Data { if chunks.isEmpty { throw MailError.closed }; return chunks.removeFirst() }
        func close() { closed = true }
    }

    func testIMAPReadsAMessageAndNeverWrites() async throws {
        let message = "From: a@b.example\r\nSubject: A2 OK {5}\r\n\r\nHello\r\n"
        let server = "* OK ready\r\n* CAPABILITY IMAP4rev1\r\nA1 OK done\r\n* 3 EXISTS\r\nA2 OK [READ-ONLY]\r\n* SEARCH 7 9\r\nA3 OK\r\n* 1 FETCH (UID 7 BODY[] {\(message.utf8.count)}\r\n\(message))\r\nA4 OK\r\n* BYE\r\nA5 OK\r\n"
        for size in [1, 7, 4096] {
            let script = Script(server, size: size)
            let session = IMAPSession(connection: script)
            try await session.signIn(user: "me@icloud.com", password: "ab\"c\\d")
            let opened = try await session.open("INBOX")
            XCTAssertTrue(opened)
            let ids = try await session.search("FROM \"bambulab.com\"")
            XCTAssertEqual(ids, [7, 9])
            let fetched = try await session.message(uid: 7)
            XCTAssertEqual(fetched, Data(message.utf8))
            await session.signOut()
            let sent = await script.sent
            XCTAssertEqual(sent.map { $0.split(separator: " ")[1].trimmingCharacters(in: .newlines) }, ["LOGIN", "EXAMINE", "UID", "UID", "LOGOUT"])
            XCTAssertEqual(sent[0], "A1 LOGIN \"me@icloud.com\" \"ab\\\"c\\\\d\"\r\n")
            XCTAssertTrue(sent[3].contains("BODY.PEEK["))
        }
    }

    func testIMAPWrongPassword() async {
        let session = IMAPSession(connection: Script("* OK ready\r\nA1 NO [AUTHENTICATIONFAILED]\r\n", size: 100))
        do { try await session.signIn(user: "a", password: "b"); XCTFail("signed in") }
        catch { XCTAssertEqual(error as? MailError, .signInRefused) }
    }

    func testAppPasswords() {
        XCTAssertEqual(MailProvider.gmail.appPassword(from: " abcd efgh ijkl mnop\n"), "abcdefghijklmnop")
        XCTAssertEqual(MailProvider.gmail.appPassword(from: "abcd\u{00A0}efgh\u{00A0}ijkl\u{00A0}mnop"), "abcdefghijklmnop")
        XCTAssertEqual(MailProvider.icloud.appPassword(from: "abcd-efgh-ijkl-mnop"), "abcd-efgh-ijkl-mnop")
        XCTAssertEqual(MailProvider.icloud.appPassword(from: "abcdefghijklmnop"), "abcd-efgh-ijkl-mnop")
        for wrong in ["", "abcd efgh ijkl mno", "abcd efgh ijkl mnopq", "MyPassword2026!!", "éééééééééééééééé"] { XCTAssertNil(MailProvider.gmail.appPassword(from: wrong), wrong) }
    }

    func testTruncatedBase64StillReads() {
        let whole = Data("PLA Basic x 1 Black (10101)".utf8).base64EncodedData()
        for cut in 1...5 { XCTAssertTrue(String(decoding: MailMessage.base64(whole.dropLast(cut)), as: UTF8.self).hasPrefix("PLA Basic x 1 Black")) }
    }

    func testScanSearchesAllMailAndReadsEachMessageOnce() async throws {
        let message = "From: noreply@bambulab.com\r\nSubject: Order US1234567 is confirmed\r\nDate: 24 Dec 2026 09:15:00 -0500\r\n\r\nPLA Basic x 3 Black (10101) / Refill / 1kg\r\n"
        let server = "* OK ready\r\nA1 OK\r\n* LIST (\\HasNoChildren) \"/\" \"INBOX\"\r\n* LIST (\\All \\HasNoChildren) \"/\" \"[Gmail]/All Mail\"\r\nA2 OK\r\nA3 OK\r\n* SEARCH 5\r\nA4 OK\r\n* SEARCH\r\nA5 OK\r\n* SEARCH 5\r\nA6 OK\r\n* 1 FETCH (UID 5 BODY[]<0> {\(message.utf8.count)}\r\n\(message))\r\nA7 OK\r\n* BYE\r\nA8 OK\r\n"
        let script = Script(server, size: 50)
        let found = try await MailScan.run(provider: .gmail, user: "a", password: "b", since: Date(timeIntervalSince1970: 1_700_000_000), connection: script)
        XCTAssertEqual(found.flatMap(\.purchases).map(\.quantity), [3])
        let sent = await script.sent
        XCTAssertEqual(sent[2], "A3 EXAMINE \"[Gmail]/All Mail\"\r\n")
        XCTAssertTrue(sent[4].contains("X-GM-RAW \"from:amazon.com (filament OR \\\"3D Printing Supplies\\\")\""), sent[4])
        let closed = await script.closed
        XCTAssertTrue(closed)
    }

    func testICloudSearchesInboxAndArchive() async throws {
        let session = IMAPSession(connection: Script("* LIST (\\Archive) \"/\" \"Archive\"\r\n* LIST () \"/\" INBOX\r\n* LIST (\\Junk) \"/\" Junk\r\nA1 OK\r\n", size: 9))
        let boxes = try await session.mailboxesToSearch()
        XCTAssertEqual(boxes, ["INBOX", "Archive"])
    }

    #if canImport(Network)
    /// Only checks that both mail servers can be reached over an encrypted connection. It does not sign in.
    func testMailServersAnswer() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE_MAIL"] == "1", "Needs the internet")
        for provider in MailProvider.allCases {
            let connection = TLSConnection(host: provider.host)
            let greeting = String(decoding: try await connection.receive(), as: UTF8.self)
            XCTAssertTrue(greeting.hasPrefix("* OK"), greeting)
            await connection.close()
        }
    }
    #endif
}
