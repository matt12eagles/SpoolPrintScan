import XCTest
@testable import FilamentCore

final class PrinterLinkTests: XCTestCase {
    func testFileNames() {
        XCTAssertEqual(PrinterLink.fileName(for: "Sample dragon"), "Sample dragon")
        XCTAssertEqual(PrinterLink.fileName(for: " Été: d/ragon\r\nDELE x "), "Ete d ragon DELE x")
        XCTAssertEqual(PrinterLink.fileName(for: "🐉"), "Model")
        XCTAssertEqual(PrinterLink.fileName(for: String(repeating: "a", count: 90)).count, 60)
    }

    func testNobodyThere() async {
        do { _ = try await PrinterLink.check(host: "127.0.0.1", code: "1", port: 1); XCTFail("Connected") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .unreachable) }
    }

    func testHomeNetworkAddresses() {
        let home = HomeNetwork(own: 0xC0A8_0114, mask: 0xFFFF_FF00)
        XCTAssertEqual(home.others.count, 253)
        XCTAssertEqual(home.others.first.map(HomeNetwork.text), "192.168.1.1")
        XCTAssertFalse(home.others.contains(home.own))
        let mesh = HomeNetwork(own: 0xC0A8_4614, mask: 0xFFFF_FC00) // 192.168.70.20 in 192.168.68.0/22
        XCTAssertEqual(mesh.others.count, 1021)
        XCTAssertEqual(mesh.others.first.map(HomeNetwork.text), "192.168.70.0")
        XCTAssertEqual(mesh.others.last.map(HomeNetwork.text), "192.168.71.254")
        XCTAssertEqual(HomeNetwork(own: 0x0A01_0203, mask: 0xFF00_0000).others.count, 1021)
        XCTAssertEqual(HomeNetwork(own: 0x0808_0808, mask: 0xFFFF_FF00).others, [])
        XCTAssertEqual(HomeNetwork(own: 0x0A01_0203, mask: 0xFFFF_FFFF).others, [])
        XCTAssertFalse(HomeNetwork(own: 0xAC20_0001, mask: 0xFFFF_FF00).isPrivate)
    }

    func testModelFromSerialNumber() {
        XCTAssertEqual(FoundPrinter(host: "", fingerprint: Data(), serial: "01P00A000000001").model, "P1S")
        XCTAssertNil(FoundPrinter(host: "", fingerprint: Data(), serial: "ZZZ").model)
        XCTAssertEqual(Printer.all.count, 16)
        XCTAssertEqual(Printer.model(serial: "32X0000"), "H3C")
        XCTAssertEqual(Printer.storage(of: "H2D"), .stick)
        XCTAssertFalse(Printer.fits(SIMD3(200, 100, 100), on: "A1 mini"))
        XCTAssertTrue(Printer.fits(SIMD3(200, 100, 100), on: "P1S"))
    }

    func testFindingNobody() async throws {
        let nobody = try await PrinterLink.find(at: [0x7F00_0001, 0x7F00_0002], port: 1)
        XCTAssertEqual(nobody, [])
        // Connecting to a broadcast address fails at once, as every connection does when the app may not use the network.
        do { _ = try await PrinterLink.find(at: [0xFFFF_FFFF]); XCTFail("Found a network") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .unreachable) }
        do { _ = try await PrinterLink.find(at: []); XCTFail("Looked without a network") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .unreachable) }
    }

    /// Runs against a file server that behaves like a P1S's, when its port and access code are given.
    func testSending() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["PRINTER_PORT"].flatMap(Int.init), let code = environment["PRINTER_CODE"] else { throw XCTSkip("No test server") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).3mf")
        try Data(repeating: 7, count: 3_000_000).write(to: file)
        let printer = try await PrinterLink.check(host: "127.0.0.1", code: code, port: port)
        XCTAssertEqual(printer.fingerprint.count, 32)
        XCTAssertFalse(printer.serial.isEmpty)
        // 127.0.0.1 to 127.0.0.100, more than one round of connections; the server answers at 127.0.0.1 only.
        let found = try await PrinterLink.find(at: (1...100).map { 0x7F00_0000 + $0 }, port: port)
        XCTAssertEqual(found, [FoundPrinter(host: "127.0.0.1", fingerprint: printer.fingerprint, serial: printer.serial)])
        let name = "Test \(Int.random(in: 1...999_999))"
        let first = try await PrinterLink.send(file, named: name, to: printer, code: code, port: port)
        XCTAssertEqual(first, name + ".gcode.3mf")
        let second = try await PrinterLink.send(file, named: name, to: printer, code: code, port: port)
        XCTAssertEqual(second, name + " 2.gcode.3mf")
        // A printer that can't encrypt the file. Only the A1 series may get it another way.
        if let port = environment["PLAIN_PORT"].flatMap(Int.init) {
            var a1 = try await PrinterLink.check(host: "127.0.0.1", code: code, port: port)
            do { _ = try await PrinterLink.send(file, named: name, to: a1, code: code, port: port); XCTFail("Sent unencrypted") }
            catch { XCTAssertEqual(error as? PrinterLinkError, .lost) }
            a1.serial = "03900A000000001"
            let stored = try await PrinterLink.send(file, named: name, to: a1, code: code, port: port)
            XCTAssertEqual(stored, name + ".gcode.3mf")
        }
        do { _ = try await PrinterLink.check(host: "127.0.0.1", code: "wrong", port: port); XCTFail("Signed in") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .badCode) }
        var other = printer
        other.fingerprint[0] ^= 1
        do { _ = try await PrinterLink.send(file, named: name, to: other, code: code, port: port); XCTFail("Trusted another machine") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .changed) }
        let task = Task { try await PrinterLink.send(file, named: name, to: printer, code: code, port: port) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Not stopped") } catch { XCTAssertTrue(error is CancellationError) }
    }
}
