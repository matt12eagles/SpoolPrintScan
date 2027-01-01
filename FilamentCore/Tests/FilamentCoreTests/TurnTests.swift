import XCTest
@testable import FilamentCore

final class TurnTests: XCTestCase {
    private func close(_ a: SIMD3<Float>?, _ b: SIMD3<Float>, _ within: Float = 0.01, line: UInt = #line) {
        guard let a else { return XCTFail("Nothing", line: line) }
        for i in 0..<3 { XCTAssertEqual(a[i], b[i], accuracy: within, line: line) }
    }

    /// The area that lies on the plate.
    private func resting(_ mesh: Mesh) -> Float {
        mesh.triangles.reduce(0) { sum, t in
            let p = [t.x, t.y, t.z].map { mesh.points[Int($0)] }
            guard p.allSatisfy({ $0.z < 0.02 }) else { return sum }
            return sum + abs((p[1].x - p[0].x) * (p[2].y - p[0].y) - (p[2].x - p[0].x) * (p[1].y - p[0].y)) / 2
        }
    }

    func testTurnsMatchTheQuarterTurns() {
        let box = Mesh.box(.zero, SIMD3(10, 20, 30)), p = SIMD3<Float>(1, 2, 3)
        XCTAssertEqual(box.turned(by: Turn(axis: 0, degrees: 90)), box.tippedForward())
        XCTAssertEqual(box.turned(by: Turn(axis: 2, degrees: 90)), box.spun())
        close(Turn(axis: 0, degrees: 90)(p), SIMD3(1, -3, 2))
        close(Turn(axis: 2, degrees: 90)(p), SIMD3(-2, 1, 3))
        close(Turn(axis: 1, degrees: 90)(SIMD3(0, 0, 1)), SIMD3(1, 0, 0))
        let turn = Turn(axis: 0, degrees: 33).then(Turn(axis: 1, degrees: -71))
        close(turn.back(turn(p)), p)
        close(turn(p), Turn(axis: 1, degrees: -71)(Turn(axis: 0, degrees: 33)(p)))
        close(Turn(from: SIMD3(0, 0, 1), to: SIMD3(0, 0, -1))(SIMD3(0, 0, 5)), SIMD3(0, 0, -5))
    }

    func testLayingEverySideOfABox() throws {
        let box = Mesh.box(.zero, SIMD3(10, 20, 30)).turned(by: Turn(axis: 0, degrees: 37).then(Turn(axis: 2, degrees: 20)))
        for at in box.triangles.indices {
            var edit = ModelEdit(name: "Box", mesh: box)
            let t = edit.original.triangles[at], area = [200, 300, 600] as [Float]
            let middle = (edit.original.points[Int(t.x)] + edit.original.points[Int(t.y)] + edit.original.points[Int(t.z)]) / 3
            edit.layFlat(try XCTUnwrap(edit.original.facing(at, near: middle)))
            XCTAssertTrue(area.contains { abs($0 - resting(edit.original)) < 1 }, "\(resting(edit.original))")
            XCTAssertEqual(edit.original.bounds!.low.z, 0, accuracy: 0.001)
        }
    }

    /// A dome touches with a point, so it has to settle on its nearest three.
    func testItNeverStandsOnAPoint() {
        var points: [SIMD3<Float>] = [SIMD3(0, 0, 20)], triangles: [SIMD3<UInt32>] = []
        for ring in 1...6 { for step in 0..<24 {
            let rise = Float(ring) * 15 * .pi / 180, around = Float(step) * 15 * .pi / 180
            points.append(SIMD3(sin(rise) * cos(around), sin(rise) * sin(around), cos(rise)) * 20)
        } }
        func at(_ ring: Int, _ step: Int) -> UInt32 { UInt32(ring == 0 ? 0 : 1 + (ring - 1) * 24 + step % 24) }
        for ring in 0..<6 { for step in 0..<24 {
            if ring > 0 { triangles.append(SIMD3(at(ring, step), at(ring + 1, step), at(ring, step + 1))) }
            triangles.append(SIMD3(at(ring, step + (ring == 0 ? 0 : 1)), at(ring + 1, step), at(ring + 1, step + 1)))
        } }
        let dome = Mesh(points: points, triangles: triangles)
        for side in [SIMD3<Float>(0, 0, 1), SIMD3(0.3, 0.2, 0.9), SIMD3(1, 0.1, 0.1), SIMD3(0, 0, -1)] {
            let laid = dome.turned(by: dome.laying(side)).onPlate()
            XCTAssertGreaterThanOrEqual(laid.points.filter { $0.z < 0.01 }.count, 3)
        }
        // Its flat side takes all the rim.
        XCTAssertGreaterThanOrEqual(dome.turned(by: dome.laying(SIMD3(0.05, 0, -1))).onPlate().points.filter { $0.z < 0.01 }.count, 24)
    }

    func testTurningByHand() {
        let box = ModelEdit(name: "Box", mesh: Mesh.box(.zero, SIMD3(10, 20, 30)))
        close(Turn(around: SIMD3(0, 0, 2), degrees: 90)(SIMD3(1, 0, 0)), SIMD3(0, 1, 0))
        XCTAssertEqual(Turn(around: SIMD3(1, 2, 3), degrees: 50).degrees, 50, accuracy: 0.01)
        // Almost flat lies down, and a spin on the plate stays.
        var edit = box
        edit.turnByHand(Turn(around: SIMD3(1, 1, 0), degrees: 6))
        XCTAssertEqual(resting(edit.original), 200, accuracy: 1)
        edit.turnByHand(Turn(axis: 2, degrees: 30))
        XCTAssertEqual(edit.size.x, 10 * cos(Float.pi / 6) + 20 * sin(Float.pi / 6), accuracy: 1.2)
        // Anything more stays as it was turned, until it is set down.
        edit = box
        edit.turnByHand(Turn(around: SIMD3(1, 1, 0), degrees: 25))
        XCTAssertEqual(resting(edit.original), 0)
        XCTAssertTrue(edit.isTilted)
        edit.snapToPlate()
        XCTAssertFalse(edit.isTilted)
        XCTAssertEqual(resting(edit.original), 600, accuracy: 1)
    }

    func testSnappingToTheBestSide() {
        // A table with its top up needs supports, so it goes on its top.
        var table = Mesh.box(SIMD3(0, 0, 30), SIMD3(60, 60, 34))
        for x in [Float(0), 54] { for y in [Float(0), 54] { table.append(Mesh.box(SIMD3(x, y, 0), SIMD3(x + 6, y + 6, 30))) } }
        for turn in [Turn.none, Turn(around: SIMD3(1, 2, 3), degrees: 77), Turn(axis: 0, degrees: 180)] {
            var edit = ModelEdit(name: "Table", mesh: table.turned(by: turn).onPlate())
            edit.setWidth(40)
            edit.snapToPlate()
            XCTAssertEqual(resting(edit.original), 3600, accuracy: 5)
            XCTAssertEqual(edit.original.bounds!.size.z, 34, accuracy: 0.05)
        }
        // Leaning on the edges of its top and its foot, it rests on points and still counts as tilted.
        var stool = Mesh.box(SIMD3(0, 0, 30), SIMD3(60, 60, 34))
        stool.append(Mesh.box(SIMD3(20, 20, 0), SIMD3(40, 40, 30)))
        var leaning = ModelEdit(name: "Stool", mesh: stool)
        leaning.layFlat(SIMD3(1, 0, -0.7))
        XCTAssertLessThan(leaning.original.laying(SIMD3(0, 0, -1)).degrees, 1)
        XCTAssertLessThan(resting(leaning.original), 40)
        XCTAssertTrue(leaning.isTilted)
        leaning.snapToPlate()
        XCTAssertFalse(leaning.isTilted)
        // A cube is fine the way it is.
        var cube = ModelEdit(name: "Cube", mesh: Mesh.box(.zero, SIMD3(10, 10, 10)))
        cube.snapToPlate()
        XCTAssertFalse(cube.isTurned)
    }

    func testSnappingALargeScanIsQuick() {
        var points: [SIMD3<Float>] = [], triangles: [SIMD3<UInt32>] = []
        for i in 0..<300 { for j in 0..<400 {
            let a = Float(i) / 299 * .pi, b = Float(j) / 400 * 2 * .pi, r = 40 + sin(a * 9) * cos(b * 7)
            points.append(SIMD3(sin(a) * cos(b), sin(a) * sin(b), max(-0.8, cos(a))) * r)
            if i > 0 { let p = UInt32(i * 400 + j), q = UInt32(i * 400 + (j + 1) % 400); triangles += [SIMD3(p - 400, p, q), SIMD3(p - 400, q, q - 400)] }
        } }
        var edit = ModelEdit(name: "Ball", mesh: Mesh(points: points, triangles: triangles))
        let start = Date()
        edit.snapToPlate()
        print("Snapped \(triangles.count) triangles in \(Date().timeIntervalSince(start)) s")
        XCTAssertFalse(edit.isTilted)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    /// The model never becomes a mirror image, keeps its colors and size, and can go back.
    func testTurningAModel() {
        var edit = ModelEdit(name: "Box", mesh: Mesh.box(.zero, SIMD3(10, 20, 30)), colors: FileColors((0..<12).map { $0 < 6 ? "#C12E1F" : "#00FF00" }))
        let start = edit.original, colors = edit.fileColors
        XCTAssertFalse(edit.isTurned)
        edit.setWidth(20)
        edit.turn(Turn(axis: 1, degrees: 45))
        XCTAssertTrue(edit.isTurned)
        XCTAssertEqual(edit.size.x, 2 * 40 / Float(2).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(edit.scale, 2)
        edit.tipForward()
        edit.spin()
        edit.layFlat(SIMD3(1, 1, 0))
        XCTAssertEqual(edit.fileColors, colors)
        func volume(_ m: Mesh) -> Float { m.triangles.reduce(0) { let a = m.points[Int($1.x)], b = m.points[Int($1.y)], c = m.points[Int($1.z)]; return $0 + (a * SIMD3(b.y * c.z - b.z * c.y, b.z * c.x - b.x * c.z, b.x * c.y - b.y * c.x)).sum() / 6 } }
        XCTAssertEqual(volume(edit.original), volume(start), accuracy: 5)
        edit.turnBack()
        XCTAssertFalse(edit.isTurned)
        for (a, b) in zip(edit.original.points, start.points) { close(a, b) }
    }
}
