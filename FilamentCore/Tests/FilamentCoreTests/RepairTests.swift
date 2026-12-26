import XCTest
@testable import FilamentCore

final class RepairTests: XCTestCase {
    func testRoundedBase() throws {
        XCTAssertNil(ModelEdit(name: "Box", mesh: .box(.zero, SIMD3(40, 40, 60))).baseCut)
        XCTAssertEqual(Mesh.box(.zero, SIMD3(40, 30, 60)).section(at: 7), 1200, accuracy: 0.1)
        // A shaker 60 mm wide with a bottom that bulges 2 mm.
        var shaker = Mesh()
        let sides = 60, rows: [(radius: Float, height: Float)] = [(0, 0), (6, 0.1), (15, 0.6), (24, 1.4), (29, 2), (30, 4), (30, 80), (0, 80)]
        for row in rows { for side in 0..<sides { let turn = Float(side) / Float(sides) * 2 * .pi; shaker.points.append(SIMD3(row.radius * cos(turn), row.radius * sin(turn), row.height)) } }
        for row in 0..<rows.count - 1 {
            for side in 0..<sides {
                let a = UInt32(row * sides + side), b = UInt32(row * sides + (side + 1) % sides), up = UInt32(sides)
                shaker.triangles += [SIMD3(a, b, b + up), SIMD3(a, b + up, a + up)]
            }
        }
        var edit = ModelEdit(name: "Shaker", mesh: shaker.welded())
        let found = try XCTUnwrap(edit.baseCut)
        XCTAssertLessThan(found.touching, 250)
        XCTAssertLessThan(found.cut, 2.1)
        XCTAssertTrue(edit.apply(.flatBase(found.cut)))
        XCTAssertNil(edit.baseCut)
    }

    /// A closed shape of rings. `radius` gets the height from 0 to 1 and the angle.
    private func turned(height: Float = 100, rings: Int = 50, sides: Int = 60, _ radius: (Float, Float) -> Float) -> Mesh {
        var mesh = Mesh()
        for ring in 0...rings {
            for side in 0..<sides {
                let angle = Float(side) / Float(sides) * 2 * .pi, up = Float(ring) / Float(rings), r = radius(up, angle)
                mesh.points.append(SIMD3(r * cos(angle) + 7, r * sin(angle) - 3, up * height))
            }
        }
        for ring in 0..<rings {
            for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), up = UInt32(sides)
                mesh.triangles += [SIMD3(a, b, b + up), SIMD3(a, b + up, a + up)]
            }
        }
        mesh.colors = mesh.points.map { $0.z > 50 ? SIMD3(200, 0, 0) : SIMD3(0, 0, 200) }
        return mesh.closingHoles()
    }

    func testMirrorCopiesTheGoodHalfWithoutASeam() throws {
        // A dent on the right side only.
        let dented = turned { _, angle in angle < 0.4 || angle > 5.9 ? 14 : 20 }
        XCTAssertTrue(dented.isClosed)
        for axis in 0...1 {
            for low in [true, false] {
                for middle: Float in [0.5, 0.437] {
                    let fixed = try XCTUnwrap(dented.mirrored(axis: axis, keepingLow: low, at: middle))
                    XCTAssertTrue(fixed.isClosed)
                    XCTAssertGreaterThan(fixed.volume, 0)
                    XCTAssertEqual(fixed.colors.count, fixed.points.count)
                    let line = dented.bounds!.low[axis] + dented.bounds!.size[axis] * middle
                    XCTAssertEqual(fixed.bounds!.center[axis], line, accuracy: 0.01)
                }
            }
        }
        let whole = turned { _, _ in 20 }, center = (7 - dented.bounds!.low.x) / dented.bounds!.size.x
        XCTAssertEqual(try XCTUnwrap(dented.mirrored(axis: 0, keepingLow: true, at: center)).volume, whole.volume, accuracy: whole.volume * 0.01)
        XCTAssertNil(dented.mirrored(axis: 0, keepingLow: true, at: -1))
    }

    /// Points past `limit` to the right are pushed back onto a flat face, as in scans of a salt shaker.
    private func cutOff(_ mesh: Mesh, at limit: Float) -> Mesh {
        var mesh = mesh
        for at in mesh.points.indices { mesh.points[at].x = min(mesh.points[at].x, limit) }
        return mesh
    }

    func testCutSideIsFoundAndMended() {
        let whole = turned { up, angle in 38 + 0.5 * sin(angle * 7 + up * 30) }
        XCTAssertEqual(whole.flatCut(), 1 * .pi / 4, accuracy: 0.1, "A flat top counts too")
        let dome = turned { up, angle in (38 + 0.5 * sin(angle * 7 + up * 30)) * (1 - 0.9 * up * up) }
        XCTAssertLessThan(dome.flatCut(), 0.03)
        let cut = cutOff(dome, at: 7 + 30)
        XCTAssertGreaterThan(cut.flatCut(), 0.1)
        XCTAssertTrue(cut.isMended(by: dome))
        XCTAssertFalse(cut.isMended(by: cut))
        // A few points outside the cut don't hide it.
        var bumpy = cut
        if let at = bumpy.points.indices.first(where: { bumpy.points[$0].x == 37 }) { bumpy.points[at].x += 0.3 }
        XCTAssertGreaterThan(bumpy.flatCut(), 0.1)
        // The table came along.
        var table = dome
        table.append(.box(SIMD3(-150, -150, -4), SIMD3(150, 150, 0)))
        XCTAssertFalse(cut.isMended(by: table))
    }

    func testMiddleLineFollowsTheGoodSide() throws {
        func place(_ mesh: Mesh, _ axis: Int, _ low: Bool) throws -> Float { mesh.bounds!.low[axis] + mesh.bounds!.size[axis] * (try XCTUnwrap(mesh.middleLine(axis: axis, keepingLow: low))) }
        // Round, with 12 mm missing on the right. The middle of what is left would be 6 mm off.
        let cut = cutOff(turned { up, angle in 38 + 0.5 * sin(angle * 7 + up * 30) }, at: 7 + 26)
        XCTAssertEqual(try place(cut, 0, true), 7, accuracy: 0.8)
        XCTAssertEqual(try place(cut, 1, true), -3, accuracy: 0.8)
        let fixed = try XCTUnwrap(cut.mirrored(axis: 0, keepingLow: true, at: try XCTUnwrap(cut.middleLine(axis: 0, keepingLow: true))))
        XCTAssertTrue(fixed.isClosed)
        XCTAssertEqual(fixed.bounds!.size.x, 77, accuracy: 1.5)
        // Four-sided, with a knob on the right that moves the middle of the box.
        let block = turned { up, angle in
            let square = 25 / max(abs(cos(angle)), abs(sin(angle)))
            return square + (angle < 0.25 && up > 0.4 && up < 0.6 ? 20 : 0)
        }
        XCTAssertEqual(try place(block, 0, true), 7, accuracy: 0.8)
        XCTAssertNil(Mesh(points: [], triangles: []).middleLine(axis: 0, keepingLow: true))
    }

    func testRoundOutlineHasNoRingsAndKeepsTheCapEdge() throws {
        // A cap 4 mm wider than the body, with small waves all the way up.
        let shaker = turned(height: 100, rings: 200) { up, _ in (up < 0.7 ? 34 : 38) + 0.25 * sin(up * 190) }
        let round = try XCTUnwrap(shaker.madeRound())
        var rows: [Float: Float] = [:]
        for point in round.points { rows[point.z] = max(rows[point.z] ?? 0, ((point.x - 7) * (point.x - 7) + (point.y + 3) * (point.y + 3)).squareRoot()) }
        let body = rows.filter { $0.key > 5 && $0.key < 67 }.values, cap = rows.filter { $0.key > 73 && $0.key < 95 }.values
        XCTAssertLessThan(body.max()! - body.min()!, 0.25)
        XCTAssertLessThan(cap.max()! - cap.min()!, 0.25)
        // The step stays within two levels, not a slope.
        XCTAssertLessThanOrEqual(rows.filter { $0.value > 34.8 && $0.value < 37.2 }.count, 1)
    }

    func testFlatBaseCutsAndCloses() throws {
        let egg = turned { up, _ in 2 + 20 * sin(up * .pi) }
        let flat = try XCTUnwrap(egg.flatBase(cutting: 10.3))
        XCTAssertTrue(flat.isClosed)
        XCTAssertEqual(flat.bounds!.size.z, 89.7, accuracy: 0.01)
        XCTAssertEqual(flat.colors.count, flat.points.count)
        XCTAssertGreaterThan(flat.points.filter { $0.z == flat.bounds!.low.z }.count, 50)
        XCTAssertLessThan(flat.volume, egg.volume)
        // Exactly through a ring of points.
        XCTAssertTrue(try XCTUnwrap(egg.flatBase(cutting: 10)).isClosed)
        XCTAssertNil(egg.flatBase(cutting: 100))
        XCTAssertNil(egg.flatBase(cutting: 0))
    }

    func testRoundShapeIgnoresDentsBumpsAndAHandle() throws {
        let profile: (Float) -> Float = { $0 < 0.7 ? 30 : 30 - ($0 - 0.7) * 60 }
        let rough = turned { up, angle in
            let handle: Float = angle > 1 && angle < 1.5 && up > 0.2 && up < 0.6 ? 25 : 0
            let dent: Float = angle > 3 && angle < 4 && up > 0.3 && up < 0.5 ? -6 : 0
            return profile(up) + handle + dent + 0.4 * sin(angle * 9 + up * 40)
        }
        let round = try XCTUnwrap(rough.madeRound())
        XCTAssertTrue(round.isClosed)
        XCTAssertGreaterThan(round.volume, 0)
        XCTAssertEqual(round.colors.count, round.points.count)
        XCTAssertEqual(round.bounds!.size.z, 100, accuracy: 0.01)
        XCTAssertEqual(round.bounds!.center.x, 7, accuracy: 0.3)
        XCTAssertEqual(round.bounds!.center.y, -3, accuracy: 0.3)
        for point in round.points where point.z > 1 && point.z < 99 {
            let r = ((point.x - 7) * (point.x - 7) + (point.y + 3) * (point.y + 3)).squareRoot()
            XCTAssertEqual(r, profile(point.z / 100), accuracy: 0.9)
        }
        XCTAssertNil(Mesh.box(SIMD3(0, 0, 0), SIMD3(100, 20, 40)).madeRound())
    }

    func testRepairsKeepTheSizeAndCanBeUndone() {
        var edit = ModelEdit(name: "Cup", mesh: turned { up, _ in 10 + 10 * sin(up * .pi) })
        let start = edit.original
        edit.setSize(axis: 2, 200)
        XCTAssertEqual(edit.size.z, 200, accuracy: 0.01)
        XCTAssertTrue(edit.apply(.flatBase(20)))
        XCTAssertEqual(edit.size.z, 180, accuracy: 0.1)
        XCTAssertTrue(edit.apply(.makeRound))
        XCTAssertTrue(edit.apply(.mirror(axis: 0, keepingLow: true, middle: 0.5)))
        XCTAssertFalse(edit.hasHoles)
        XCTAssertFalse(edit.apply(.flatBase(5000)))
        for _ in 0..<3 { edit.undoMend() }
        XCTAssertFalse(edit.canUndoMend)
        XCTAssertEqual(edit.original, start)
        edit.setSize(axis: 0, .nan)
        XCTAssertEqual(edit.size.z, 200, accuracy: 0.01)
    }

    func testViewMapPointsToTheNearestGap() {
        var map = ViewMap()
        // A level walk to the right, three quarters of the way around.
        for degrees in stride(from: 0, through: 270, by: 10) {
            let a = Float(degrees) * .pi / 180
            map.add(offset: SIMD3(sin(a) * 0.5, 0.2, cos(a) * 0.5))
        }
        XCTAssertEqual(map.level, .middle)
        XCTAssertEqual(map.lap(.middle).share, 0.8, accuracy: 0.05)
        XCTAssertEqual(map.nextGap, 20)
        XCTAssertEqual(map.lap(.high).share, 0)
        for degrees in stride(from: 280, to: 360, by: 10) {
            let a = Float(degrees) * .pi / 180
            map.add(offset: SIMD3(sin(a) * 0.5, 0.2, cos(a) * 0.5))
        }
        XCTAssertNil(map.nextGap)
        map.add(offset: SIMD3(0, 0.6, 0.4))
        XCTAssertEqual(map.level, .high)
        map.add(offset: SIMD3(.nan, 0, 0))
        XCTAssertEqual(map.level, .high)
    }
}
