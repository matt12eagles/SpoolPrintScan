import XCTest
@testable import FilamentCore

final class PrintMaterialTests: XCTestCase {
    private func roll(_ material: String, _ name: String, _ hex: String) -> Filament { Filament(brand: "", material: material, color: name, hexes: [hex]) }
    private func color(_ name: String, _ hex: String) -> Paint.Roll { Paint.Roll(colorName: name, hex: hex) }

    func testMaterialOfAPrint() {
        let white = roll("PLA", "White", "#FFFFFF"), black = roll("PETG", "Black", "#000000"), blackPLA = roll("PLA", "Black", "#000000")
        func of(_ rolls: [Paint.Roll], loaded: [Filament] = [], shelf: [Filament]) -> PrintMaterial? { PrintMaterial.of(rolls, loaded: loaded, shelf: shelf) }
        let w = color("White", "#FFFFFF"), b = color("Black", "#000000")
        XCTAssertEqual(of([w], shelf: [white, black]), .pla)
        XCTAssertEqual(of([b], shelf: [white, black]), .petg)
        XCTAssertNil(of([w, b], shelf: [white, black]), "Two materials")
        XCTAssertEqual(of([w, b], shelf: [white, black, blackPLA]), .pla, "Only PLA has both")
        XCTAssertNil(of([b], shelf: [black, blackPLA]), "Could be either")
        XCTAssertEqual(of([b], loaded: [black], shelf: [blackPLA]), .petg, "The printer comes first")
        XCTAssertNil(of([w], shelf: []))
        XCTAssertNil(of([], shelf: [white]))
        XCTAssertNil(of([color("Clear", "#EEEEEE")], shelf: [roll("ABS", "Clear", "#EEEEEE")]))
        XCTAssertEqual(PrintMaterial.petg.misfits([w, b, color("Red", "#FF0000")], loaded: [], shelf: [white, black]), [w])
        XCTAssertEqual(PrintMaterial.pla.misfits([w, b], loaded: [], shelf: [white, black, blackPLA]), [])
    }

    /// A loaded PETG roll doesn't end up next to a PLA roll from the shelf.
    func testRollsForOnePrintShareAMaterial() throws {
        let file = try XCTUnwrap(FileColors((0..<12).map { $0 < 6 ? "#C12E1F" : "#00FF00" }))
        let areas = try XCTUnwrap(ColorAreas(file, on: Mesh.box(.zero, SIMD3(10, 10, 10)), count: 10))
        let shelf = [roll("PLA", "Red", "#C12E1F"), roll("PLA", "Green", "#00FF00")]
        XCTAssertEqual(Set(areas.rolls(from: shelf, loaded: [roll("PETG", "Red", "#C0301F")]).map(\.filament.material)), ["PLA"])
        let loaded = [roll("PETG", "Red", "#C0301F"), roll("PETG", "Green", "#00FF00")]
        XCTAssertEqual(Set(areas.rolls(from: shelf, loaded: loaded).map(\.filament.material)), ["PETG"])
    }
}
