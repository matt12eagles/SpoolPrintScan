import XCTest
@testable import FilamentCore

final class ColorAreaTests: XCTestCase {
    /// A ball 40 mm across: orange, darker toward the bottom, with a cream belly, a black eye and specks.
    private func scan() -> Mesh {
        let rings = 80, sides = 160
        var mesh = Mesh()
        for ring in 0...rings {
            let up = Float(ring) / Float(rings) * .pi
            for side in 0..<sides {
                let turn = Float(side) / Float(sides) * 2 * .pi
                mesh.points.append(SIMD3(sin(up) * cos(turn), sin(up) * sin(turn), -cos(up)) * 20)
            }
        }
        for ring in 0..<rings {
            for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), over = UInt32(sides)
                mesh.triangles += [SIMD3(a, b, b + over), SIMD3(a, b + over, a + over)]
            }
        }
        mesh = mesh.welded()
        func near(_ p: SIMD3<Float>, _ q: SIMD3<Float>, _ reach: Float) -> Bool { ((p - q) * (p - q)).sum() < reach * reach }
        mesh.colors = mesh.points.enumerated().map { at, p in
            var color = SIMD3<Float>(235, 110, 20)
            if near(p, SIMD3(0, -20, -4), 10) { color = SIMD3(245, 225, 170) }
            if near(p, SIMD3(6, -17, 9), 3.2) { color = SIMD3(25, 22, 24) }
            if at % 97 == 0 { color = SIMD3(120, 120, 130) }
            return SIMD3<UInt8>(clamping: SIMD3<Int>(color * (0.8 + 0.2 * p.z / 20)))
        }
        return mesh
    }

    func testThreeColorsWithoutSpecks() throws {
        let mesh = scan(), areas = try XCTUnwrap(ColorAreas(of: mesh, count: 3))
        XCTAssertEqual(areas.colors.count, 3)
        for (color, hex) in zip(areas.colors, ["#C86010", "#D5C494", "#1A1819"]) { XCTAssertLessThan(ColorDistance.between(color.hex, hex), 14, color.hex) }
        func area(_ at: SIMD3<Float>) -> UInt8 {
            areas.points[mesh.points.indices.min { a, b in ((mesh.points[a] - at) * (mesh.points[a] - at)).sum() < ((mesh.points[b] - at) * (mesh.points[b] - at)).sum() }!]
        }
        XCTAssertEqual(area(SIMD3(0, 20, 0)), 0)
        XCTAssertEqual(area(SIMD3(0, 0, -20)), 0, "The shaded underside is still orange")
        XCTAssertEqual(area(SIMD3(0, -20, -4)), 1)
        XCTAssertEqual(area(SIMD3(6, -17, 9)), 2)
        XCTAssertTrue(mesh.points.indices.filter { mesh.points[$0].y > 5 }.allSatisfy { areas.points[$0] == 0 }, "A speck kept its own color")
        XCTAssertEqual(ColorAreas(of: mesh, count: 3), areas)
    }

    /// Colors measured on a real scan of a painted figure in a dim room, in light and in shade.
    func testShadeIsNotAColor() throws {
        var mesh = scan()
        let bands: [(top: Float, lit: SIMD3<Float>, shade: SIMD3<Float>)] = [
            (-13, SIMD3(0xA7, 0x2C, 0x2D), SIMD3(0x8C, 0x33, 0x24)), (-9, SIMD3(0xDB, 0xB5, 0x0E), SIMD3(0xDC, 0xB5, 0x0E)),
            (8, SIMD3(0xEC, 0x7D, 0x0E), SIMD3(0xB3, 0x44, 0x06)), (12, SIMD3(0xA9, 0x80, 0x66), SIMD3(0x95, 0x6B, 0x53)),
            (15, SIMD3(0x30, 0x14, 0x12), SIMD3(0x28, 0x10, 0x10)), (21, SIMD3(0xEC, 0x7D, 0x0E), SIMD3(0x79, 0x38, 0x1D)),
        ]
        mesh.colors = mesh.points.map { p in
            let band = bands.first { p.z <= $0.top }!
            return SIMD3<UInt8>(clamping: SIMD3<Int>(p.x > 0 ? band.lit : band.shade))
        }
        XCTAssertEqual(ColorAreas.suggestedCount(for: mesh), 5, "\(ColorAreas(of: mesh, count: 7)!.colors)")
        let areas = try XCTUnwrap(ColorAreas(of: mesh, count: 5))
        for (top, _, _) in bands {
            let near = mesh.points.indices.filter { abs(mesh.points[$0].z - (top - 1.5)) < 0.4 }
            XCTAssertEqual(Set(near.map { areas.points[$0] }).count, 1, "Shade split the band under \(top)")
        }
        func roll(_ code: String) -> Filament { ColorCatalog.bambu.entry(code: code)!.filament }
        let codes = areas.rolls(from: ["10101", "10100", "10300", "10200", "10400", "10800"].map(roll)).compactMap(\.filament.code)
        XCTAssertTrue(Set(codes).isSuperset(of: ["10300", "10101", "10200", "10400"]), "\(codes) \(areas.colors)")
    }

    func testSwapCost() {
        let red = Paint.Roll(colorName: "Red", hex: "#FF0000"), white = Paint.Roll(colorName: "White", hex: "#FFFFFF")
        let box = Mesh.box(.zero, SIMD3(10, 10, 10))
        XCTAssertEqual(SwapCost([ModelPart(name: "A", mesh: box, colorName: "Red", hex: "#FF0000")]).swaps, 0)
        // One side in white: two colors on all 50 layers.
        let paint = Paint(areas: (0..<12).map { $0 == 4 || $0 == 5 ? 1 : 0 }, rolls: [red, white])
        XCTAssertEqual(SwapCost([ModelPart(name: "A", mesh: box, colorName: "Red", hex: "#FF0000", paint: paint)]).swaps, 50)
        XCTAssertEqual(SwapCost([ModelPart(name: "A", mesh: box, colorName: "Red", hex: "#FF0000", paint: Paint(areas: paint.areas, rolls: [red, red]))]).swaps, 0)
    }

    func testRepaintingAPatch() throws {
        let mesh = scan()
        var areas = try XCTUnwrap(ColorAreas(of: mesh, count: 3))
        let before = try XCTUnwrap(areas.painted(mesh)), eye = try XCTUnwrap(before.areas.firstIndex(of: 2))
        XCTAssertFalse(areas.repaint(patchAt: before.mesh.triangles[eye], painted: 2, as: 2, on: mesh))
        XCTAssertTrue(areas.repaint(patchAt: before.mesh.triangles[eye], painted: 2, as: 1, on: mesh))
        XCTAssertFalse(areas.points.contains(2))
        XCTAssertEqual(areas.colors[2].share, 0)
        XCTAssertEqual(areas.colors.reduce(0) { $0 + $1.share }, 1, accuracy: 0.001)
        let after = try XCTUnwrap(areas.painted(mesh)), rolls = ["#FF0000", "#FFFFFF", "#000000"].map { Paint.Roll(colorName: $0, hex: $0) }
        XCTAssertTrue(after.mesh.isClosed)
        XCTAssertEqual(Paint(areas: after.areas, rolls: rolls).joined.rolls.count, 2)
    }

    func testCreamInLamplight() {
        let shelf = ["10101", "10100", "10301", "10300", "10400", "10200", "10201", "10603"].map { ColorCatalog.bambu.entry(code: $0)!.filament }
        for (hex, code) in [("#B2876C", "10201"), ("#AE8970", "10201"), ("#E26E0C", "10301"), ("#A52F30", "10200"), ("#EBBB11", "10400"), ("#250A09", "10101"), ("#302018", "10101")] {
            let best = ColorAreas.rolls(for: [PhotoColor(hex: hex, share: 1)], from: shelf)[0]
            XCTAssertEqual(best.filament.code, code, hex)
            XCTAssertTrue(best.isClose, hex)
        }
    }

    func testCounts() throws {
        let mesh = scan()
        XCTAssertEqual(ColorAreas(of: mesh, count: 1)?.colors.count, 1)
        for count in [2, 6, 10] { XCTAssertLessThanOrEqual(try XCTUnwrap(ColorAreas(of: mesh, count: count)).colors.count, count) }
        XCTAssertEqual(ColorAreas.suggestedCount(for: mesh), 3)
        XCTAssertNil(ColorAreas(of: Mesh.box(.zero, SIMD3(1, 1, 1)), count: 3))
    }

    func testPaintingKeepsTheShape() throws {
        let mesh = scan(), areas = try XCTUnwrap(ColorAreas(of: mesh, count: 3)), painted = try XCTUnwrap(areas.painted(mesh))
        XCTAssertEqual(painted.areas.count, painted.mesh.triangles.count)
        XCTAssertGreaterThan(painted.mesh.triangles.count, mesh.triangles.count)
        XCTAssertTrue(painted.mesh.isClosed)
        XCTAssertEqual(painted.mesh.volume, mesh.volume, accuracy: 0.5)
        XCTAssertNil(areas.painted(Mesh.box(.zero, SIMD3(1, 1, 1))))
    }

    func testRolls() throws {
        let areas = try XCTUnwrap(ColorAreas(of: scan(), count: 3))
        func roll(_ code: String) -> Filament { ColorCatalog.bambu.entry(code: code)!.filament }
        let shelf = [roll("10101"), roll("10100"), roll("10300")]
        let rolls = areas.rolls(from: shelf)
        XCTAssertEqual(rolls.map(\.filament.code), ["10300", "10100", "10101"])
        XCTAssertTrue(rolls[0].isClose)
        let blue = areas.better(than: [roll("10601")])
        XCTAssertNotNil(blue[0])
        XCTAssertNil(areas.better(than: shelf)[0])
    }

    func testPainted3MF() throws {
        let mesh = scan(), areas = try XCTUnwrap(ColorAreas(of: mesh, count: 3)), painted = try XCTUnwrap(areas.painted(mesh))
        let orange = Paint.Roll(colorName: "Orange", hex: "#FF6A13"), black = Paint.Roll(colorName: "Black", hex: "#000000")
        // The belly prints in the same roll as the body, so two colors remain.
        let paint = Paint(areas: painted.areas, rolls: [orange, orange, black])
        let parts = [ModelPart(name: "Model", mesh: painted.mesh, colorName: "Orange", hex: "#FF6A13", paint: paint),
                     ModelPart(name: "Text", mesh: .box(SIMD3(30, 0, 0), SIMD3(40, 5, 5)), colorName: "White", hex: "#FFFFFF")]
        let data = ThreeMF.write(parts, title: "Scan")
        let model = String(decoding: try Zip.read(data) { $0.hasSuffix(".model") }["3D/3dmodel.model"]!, as: UTF8.self)
        XCTAssertEqual(model.components(separatedBy: "<m:color ").count - 1, 3)
        XCTAssertEqual(model.components(separatedBy: "p1=\"1\"").count - 1, painted.areas.filter { $0 == 2 }.count)
        XCTAssertTrue(model.contains("name=\"Text\" pid=\"1\" pindex=\"2\""))
        XCTAssertEqual(try ThreeMF.read(data).triangles.count, painted.mesh.triangles.count + 12)
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("painted.3mf"))
    }
}
