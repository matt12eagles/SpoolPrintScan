import XCTest
@testable import FilamentCore

final class TapPaintTests: XCTestCase {
    private let red = "#C12E1F", black = "#000000", plain = FileColors(hexes: ["#FFFFFF"], faces: [])

    private func area(_ edit: ModelEdit, _ hex: String) -> Float {
        guard let colors = edit.fileColors, let at = colors.hexes.firstIndex(of: hex) else { return 0 }
        return zip(colors.faces, edit.original.triangles).reduce(0) { $1.0 == UInt8(at) ? $0 + edit.original.area(of: $1.1) : $0 }
    }

    /// A triangle on the top of the model.
    private func top(_ mesh: Mesh) -> Int { mesh.triangles.firstIndex { t in (0..<3).allSatisfy { mesh.points[Int(t[$0])].z == mesh.bounds!.high.z } }! }

    func testSurfaceStopsAtEdgesAndPieceDoesNot() throws {
        var mesh = Mesh.box(.zero, SIMD3(20, 30, 10))
        mesh.append(.box(SIMD3(40, 0, 0), SIMD3(50, 10, 10)))
        var edit = ModelEdit(name: "Boxes", mesh: mesh)
        XCTAssertFalse(edit.hasColors)
        XCTAssertTrue(edit.paint(top(edit.original), at: .zero, .surface(bend: 30), hex: red, now: plain))
        XCTAssertEqual(area(edit, red), 600, accuracy: 0.1)
        XCTAssertTrue(edit.isPainted)
        XCTAssertTrue(edit.hasColors)
        // The same tap again changes nothing.
        XCTAssertFalse(edit.paint(top(edit.original), at: .zero, .surface(bend: 30), hex: red, now: edit.fileColors!))
        XCTAssertTrue(edit.paint(top(edit.original), at: .zero, .piece, hex: black, now: edit.fileColors!))
        XCTAssertEqual(area(edit, black), 2 * (600 + 200 + 300), accuracy: 0.1)
        XCTAssertEqual(edit.fileColors?.hexes.count, 2, "Red was painted over")
        edit.undoMend()
        XCTAssertEqual(area(edit, red), 600, accuracy: 0.1)
        edit.undoMend()
        XCTAssertNil(edit.fileColors)
        XCTAssertFalse(edit.isPainted)
    }

    func testSpotIsRoundAndKeepsTheShape() throws {
        // Two huge triangles on top, so the spot needs finer ones.
        var edit = ModelEdit(name: "Plate", mesh: .box(.zero, SIMD3(100, 80, 2)))
        edit.scale = 2
        for level in [0, 1] {
            edit.smooth(level)
            let height = edit.original.bounds!.high.z, before = edit.original.volume, middle = edit.original.bounds!.center
            let point = SIMD3(middle.x + 11, middle.y - 7, height)
            let face = edit.original.triangles.indices.min { a, b in
                func away(_ f: Int) -> Float { let t = edit.original.triangles[f]; return FileColors.gap(point, edit.original.points[Int(t.x)], edit.original.points[Int(t.y)], edit.original.points[Int(t.z)]) }
                return away(a) < away(b)
            }!
            XCTAssertTrue(edit.paint(face, at: point * 2, .spot(radius: 10), hex: red, now: plain))
            XCTAssertTrue(edit.original.isClosed)
            XCTAssertEqual(edit.original.volume, before, accuracy: before * 0.001)
            if level == 0 { XCTAssertEqual(area(edit, red), .pi * 25, accuracy: 4) } else { XCTAssertGreaterThan(area(edit, red), 40) }
            XCTAssertLessThan(edit.original.triangles.count, 3000)
            let parts = edit.parts(from: [Filament(brand: "", material: "PLA", color: "White", hexes: ["#FFFFFF"]), Filament(brand: "", material: "PLA", color: "Red", hexes: [red])],
                                   plain: Filament(brand: "", material: "PLA", color: "White", hexes: ["#FFFFFF"]))
            XCTAssertEqual(parts[0].rolls.map(\.colorName).sorted(), ["Red", "White"])
            XCTAssertEqual(parts[0].paint?.areas.count, parts[0].mesh.triangles.count)
            // Smoothing works on the same triangles, and undo gives the first shape back.
            edit.smooth(2)
            XCTAssertEqual(edit.fileColors?.faces.count, edit.original.triangles.count)
            edit.undoMend()
            XCTAssertNil(edit.fileColors)
            XCTAssertEqual(edit.original.triangles.count, 12)
        }
    }

    func testNoMoreColorsThanAPrintCanHave() {
        var mesh = Mesh()
        for at in 0..<12 { mesh.append(.box(SIMD3(Float(at) * 10, 0, 0), SIMD3(Float(at) * 10 + 5, 5, 5))) }
        var edit = ModelEdit(name: "Many", mesh: mesh), now = plain, worked = 0
        for at in 0..<11 {
            if edit.paint(at * 12, at: .zero, .piece, hex: String(format: "#0000%02X", at * 20), now: now) { worked += 1; now = edit.fileColors! }
        }
        XCTAssertEqual(worked, 9)
        XCTAssertEqual(edit.fileColors?.hexes.count, 10)
    }

    func testLargeModelIsQuick() {
        var mesh = Mesh()
        let side = 400
        for y in 0...side { for x in 0...side { mesh.points.append(SIMD3(Float(x) / 4, Float(y) / 4, sin(Float(x) / 20) * 3)) } }
        for y in 0..<side { for x in 0..<side {
            let a = UInt32(y * (side + 1) + x), up = UInt32(side + 1)
            mesh.triangles += [SIMD3(a, a + 1, a + up), SIMD3(a + 1, a + up + 1, a + up)]
        } }
        var edit = ModelEdit(name: "Wave", mesh: mesh)
        let began = Date()
        XCTAssertTrue(edit.paint(5000, at: .zero, .surface(bend: 20), hex: red, now: plain))
        XCTAssertEqual(edit.fileColors?.hexes, [red])
        print("Paint: 320,000 triangles in \(Date().timeIntervalSince(began)) s")
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }
}
