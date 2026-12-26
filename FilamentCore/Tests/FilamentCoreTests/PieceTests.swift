import XCTest
@testable import FilamentCore

final class PieceTests: XCTestCase {
    private static let rolls = [Paint.Roll(colorName: "Orange", hex: "#FF6A13"), Paint.Roll(colorName: "Black", hex: "#000000"), Paint.Roll(colorName: "White", hex: "#FFFFFF")]

    /// A rounded post, 40 mm wide and 80 mm tall, painted by the middle of each triangle.
    func post(_ color: (SIMD3<Float>) -> UInt8) -> ModelPart {
        let rings = 60, sides = 90
        var mesh = Mesh()
        for ring in 0...rings {
            let up = Float(ring) / Float(rings) * .pi
            for side in 0..<sides {
                let turn = Float(side) / Float(sides) * 2 * .pi
                mesh.points.append(SIMD3(20 * sin(up) * cos(turn), 20 * sin(up) * sin(turn), 40 - 40 * cos(up)))
            }
        }
        for ring in 0..<rings {
            for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), over = UInt32(sides)
                mesh.triangles += [SIMD3(a, b, b + over), SIMD3(a, b + over, a + over)]
            }
        }
        mesh = mesh.welded()
        let areas = mesh.triangles.map { color((mesh.points[Int($0.x)] + mesh.points[Int($0.y)] + mesh.points[Int($0.z)]) / 3) }
        return ModelPart(name: "Post", mesh: mesh, colorName: "Orange", hex: "#FF6A13", paint: Paint(areas: areas, rolls: Self.rolls))
    }

    func near(_ p: SIMD3<Float>, _ q: SIMD3<Float>, _ reach: Float) -> Bool { ((p - q) * (p - q)).sum() < reach * reach }

    private func check(_ made: Pieces, of part: ModelPart, line: UInt = #line) {
        for piece in made.pieces {
            XCTAssertTrue(piece.mesh.isClosed, "Piece \(piece.id) has holes", line: line)
            XCTAssertGreaterThan(piece.mesh.volume, 0, "Piece \(piece.id) is inside out", line: line)
        }
        let whole = part.mesh.volume, sum = made.pieces.reduce(0) { $0 + $1.mesh.volume }
        XCTAssertLessThan(sum, whole * 1.001, line: line)
        XCTAssertGreaterThan(sum, whole * 0.96, line: line)
    }

    func testAPatchIsSetIn() throws {
        let part = post { self.near($0, SIMD3(0, -20, 40), 9) ? 1 : self.near($0, SIMD3(20, 0, 40), 2) ? 2 : 0 }
        let made = try XCTUnwrap(Pieces(part, detail: 70))
        check(made, of: part)
        XCTAssertEqual(made.pieces.map(\.roll.colorName), ["Orange", "Black"])
        XCTAssertEqual(made.tooSmall, 1)
        XCTAssertEqual(made.pieces[1].depth, 3)
        XCTAssertLessThan(made.pieces[1].pull.y, -0.95)
        XCTAssertEqual(made.pieces[0].pull, .zero)
        let size = try XCTUnwrap(made.pieces[1].mesh.bounds).size
        XCTAssertEqual(size.x, 18, accuracy: 1.5)
        XCTAssertLessThan(size.y, 6)
        // It lies on its glued side.
        XCTAssertLessThan(try XCTUnwrap(made.plates().first { $0.roll.colorName == "Black" }).mesh.bounds!.size.z, 6)
    }

    func testABandAndATipGoAllTheWayThrough() throws {
        let part = post { (30...45).contains($0.z) ? 1 : $0.z > 66 ? 2 : 0 }
        let made = try XCTUnwrap(Pieces(part, detail: 70))
        check(made, of: part)
        // Two orange ends, a black slice and a white tip.
        XCTAssertEqual(made.pieces.filter { $0.roll.colorName == "Orange" }.count, 2)
        let band = try XCTUnwrap(made.pieces.first { $0.roll.colorName == "Black" })
        XCTAssertNil(band.depth)
        XCTAssertEqual(try XCTUnwrap(band.mesh.bounds).size.x, 40, accuracy: 1)
        XCTAssertGreaterThan(band.mesh.volume, 14_000)
        let plates = made.plates()
        XCTAssertEqual(plates.count, 3)
        XCTAssertEqual(plates.reduce(0) { $0 + $1.count }, made.pieces.count)
        for plate in plates {
            XCTAssertEqual(plate.mesh.bounds!.low.z, 0, accuracy: 0.001)
            XCTAssertFalse(plate.isTooLarge)
        }
    }

    /// A cap that reaches over the widest part on one side only comes off tilted, and what catches must stay behind.
    func testPiecesSlideOut() throws {
        let part = post { $0.z > 36 + $0.x * 0.5 ? 1 : self.near($0, SIMD3(-19, 0, 24), 8) ? 2 : 0 }
        let made = try XCTUnwrap(Pieces(part, detail: 70))
        check(made, of: part)
        for piece in made.pieces where piece.pull != .zero {
            let others = made.pieces.filter { $0.id != piece.id }.map(\.mesh)
            for distance in [Float(1), 3, 8, 20] {
                let moved = piece.mesh.points.enumerated().filter { $0.offset % 80 == 0 }.map { $0.element + piece.pull * distance }
                let caught = moved.filter { point in others.contains { $0.holds(point) } }
                XCTAssertLessThan(Double(caught.count), Double(moved.count) * 0.01 + 1, "Piece \(piece.id) catches after \(distance) mm")
            }
        }
    }

    func testALooseEndIsKept() throws {
        // A thick ring of another color all around leaves the tip as a separate piece of the body's color.
        let part = post { (52...62).contains($0.z) ? 1 : 0 }
        let made = try XCTUnwrap(Pieces(part, detail: 70))
        check(made, of: part)
        XCTAssertEqual(made.pieces.filter { $0.roll.colorName == "Orange" }.count, 2)
        // Two boxes come apart whole, and a sheet is as thick as it looks.
        var two = Mesh.box(.zero, SIMD3(10, 10, 10))
        let sheet = Mesh.box(SIMD3(20, 0, 0), SIMD3(120, 100, 0.2)), start = UInt32(two.points.count)
        two.points += sheet.points
        two.triangles += sheet.triangles.map { $0 &+ SIMD3(repeating: start) }
        let apart = two.separated()
        XCTAssertEqual(apart.map(\.triangles.count), [12, 12])
        XCTAssertEqual(apart[0].bounds?.size, SIMD3(10, 10, 10))
        XCTAssertEqual(apart[1].thickness, 0.2, accuracy: 0.01)
    }

    func testOneColorHasNoPieces() {
        XCTAssertNil(Pieces(post { _ in 0 }))
        XCTAssertNil(Pieces(ModelPart(name: "Box", mesh: .box(.zero, SIMD3(1, 1, 1)), colorName: "Red", hex: "#FF0000")))
    }
}

extension Mesh {
    /// Whether a point is inside, by a few tenths of a millimeter at least in the direction it is tested in.
    fileprivate func holds(_ p: SIMD3<Float>) -> Bool {
        func crossings(_ p: SIMD3<Float>) -> Int {
            triangles.reduce(0) { sum, t in
                let a = points[Int(t.x)] - p, b = points[Int(t.y)] - p, c = points[Int(t.z)] - p
                let area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
                guard area != 0 else { return sum }
                let u = (b.x * c.y - c.x * b.y) / area, v = (c.x * a.y - a.x * c.y) / area, w = 1 - u - v
                return u >= 0 && v >= 0 && w >= 0 && u * a.z + v * b.z + w * c.z > 0 ? sum + 1 : sum
            }
        }
        return [SIMD3<Float>(0.3, 0, 0), SIMD3(-0.3, 0, 0), SIMD3(0, 0.3, 0), SIMD3(0, -0.3, 0), SIMD3(0, 0, 0.3), SIMD3(0, 0, -0.3)].allSatisfy { crossings(p + $0 + SIMD3(0.0013, 0.0017, 0)) % 2 == 1 }
    }
}
