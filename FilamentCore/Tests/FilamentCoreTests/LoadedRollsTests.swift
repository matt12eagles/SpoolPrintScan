import XCTest
@testable import FilamentCore

final class LoadedRollsTests: XCTestCase {
    static let report = ##"{"print":{"command":"push_status","gcode_state":"IDLE","ams":{"ams":[{"id":"0","tray":[{"id":"0"},{"id":"1","tray_type":"PLA","tray_color":"000000FF","cols":["000000FF"]},{"id":"2","tray_type":"PLA","tray_color":"C12E1FFF"},{"id":"3","tray_type":"PETG","tray_color":"12345678"}]}]},"vt_tray":{"id":"254","tray_type":"","tray_color":"00000000"}}}"##

    func testReport() throws {
        let rolls = try XCTUnwrap(LoadedRolls(report: Data(Self.report.utf8)))
        XCTAssertEqual(rolls.slots.map(\.name), ["A1", "A2", "A3", "A4"])
        XCTAssertEqual(rolls.slots.map(\.isEmpty), [true, false, false, false])
        XCTAssertEqual(rolls.slots[2].hexes, ["#C12E1F"])
        XCTAssertNil(LoadedRolls(report: Data(##"{"print":{"command":"push_status","ams":{"ams":[]}}}"##.utf8)))
        XCTAssertNil(LoadedRolls(report: Data("{}".utf8)))
        let holder = try XCTUnwrap(LoadedRolls(report: Data(##"{"print":{"gcode_state":"IDLE","vt_tray":{"id":"254","tray_type":"PLA","tray_color":"FFFFFFFF"}}}"##.utf8)))
        XCTAssertEqual(holder.slots.map(\.name), ["Spool holder"])
        let two = try XCTUnwrap(LoadedRolls(report: Data(##"{"print":{"gcode_state":"IDLE","ams":{"ams":[]},"vir_slot":[{"id":"255","tray_type":"PLA","tray_color":"FFFFFFFF"},{"id":"254","tray_type":"PLA","tray_color":"000000FF"}]}}"##.utf8)))
        XCTAssertEqual(two.slots.map(\.name), ["Spool holder", "Spool holder 2"])
    }

    func testNames() throws {
        let rolls = try XCTUnwrap(LoadedRolls(report: Data(Self.report.utf8)))
        let mine = Filament(brand: "Mine", material: "PLA", color: "Coal", hexes: ["#010101"])
        let found = rolls.filaments(shelf: [mine])
        XCTAssertEqual(found.map(\.slot.name), ["A2", "A3", "A4"])
        XCTAssertEqual(found[0].filament, mine)
        XCTAssertEqual(found[1].filament.brand, "Bambu Lab")
        XCTAssertEqual(found[2].filament.material, "PETG")
        var hand = LoadedRolls.empty()
        hand.slots[1].chosen = mine
        XCTAssertEqual(hand.filaments(shelf: []).map(\.slot.name), ["A2"])
        XCTAssertEqual(try JSONDecoder().decode(LoadedRolls.self, from: JSONEncoder().encode(hand)), hand)
    }

    func testLoadedRollsComeFirst() throws {
        let box = Mesh.box(.zero, SIMD3(10, 10, 10))
        let file = try XCTUnwrap(FileColors((0..<12).map { $0 < 6 ? "#C12E1F" : "#00FF00" }))
        let areas = try XCTUnwrap(ColorAreas(file, on: box, count: 10))
        func roll(_ name: String, _ hex: String) -> Filament { Filament(brand: "", material: "PLA", color: name, hexes: [hex]) }
        let found = areas.rolls(from: [roll("Exact red", "#C12E1F"), roll("Green", "#00FF00")], loaded: [roll("Loaded red", "#C0301F"), roll("Blue", "#0000FF")])
        XCTAssertEqual(Set(found.map(\.filament.color)), ["Loaded red", "Green"])
        XCTAssertTrue(found.allSatisfy(\.isClose))
    }

    /// Runs against a stand-in for a printer's status service, when its port and access code are given.
    func testAskingThePrinter() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["STATUS_PORT"].flatMap(Int.init), let code = environment["PRINTER_CODE"], let files = environment["PRINTER_PORT"].flatMap(Int.init) else { throw XCTSkip("No test server") }
        var printer = try await PrinterLink.check(host: "127.0.0.1", code: code, port: files)
        let first = try await PrinterLink.loaded(in: printer, code: code, port: port)
        XCTAssertEqual(first.rolls, LoadedRolls(report: Data(Self.report.utf8)))
        // The stand-in's status service may have its own certificate; it is learned once, and then has to stay the same.
        printer = first.printer
        _ = try await PrinterLink.loaded(in: printer, code: code, port: port)
        do { _ = try await PrinterLink.loaded(in: printer, code: "wrong", port: port); XCTFail("Signed in") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .badCode) }
        printer.statusFingerprint = Data(repeating: 1, count: 32)
        do { _ = try await PrinterLink.loaded(in: printer, code: code, port: port); XCTFail("Trusted another machine") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .changed) }
        printer.statusFingerprint = nil
        printer.fingerprint = Data(repeating: 1, count: 32)
        printer.serial = "other"
        do { _ = try await PrinterLink.loaded(in: printer, code: code, port: port); XCTFail("Trusted another printer") }
        catch { XCTAssertEqual(error as? PrinterLinkError, .changed) }
    }
}
