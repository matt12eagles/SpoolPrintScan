import XCTest
@testable import FilamentCore

final class PhotoPaintTests: XCTestCase {
    /// A figure of balls with a known color per triangle: body, belly, ears, nose, feet and a tail that shows from which side it is seen.
    private func figure() -> (mesh: Mesh, faces: [UInt8]) {
        var mesh = Mesh(), faces: [UInt8] = []
        func ball(_ middle: SIMD3<Float>, _ size: SIMD3<Float>, _ color: (SIMD3<Float>) -> UInt8) {
            let rings = 36, sides = 60
            var part = Mesh()
            for ring in 0...rings { for side in 0..<sides {
                let up = Float(ring) / Float(rings) * .pi, turn = Float(side) / Float(sides) * 2 * .pi
                part.points.append(middle + size * SIMD3(sin(up) * cos(turn), sin(up) * sin(turn), -cos(up)))
            } }
            for ring in 0..<rings { for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), up = UInt32(sides)
                part.triangles += [SIMD3(a, b, b + up), SIMD3(a, b + up, a + up)]
            } }
            part = part.welded()
            for t in part.triangles { faces.append(color(((part.points[Int(t.x)] + part.points[Int(t.y)] + part.points[Int(t.z)]) / 3 - middle) / size)) }
            mesh.append(part)
        }
        ball(SIMD3(0, 0, 30), SIMD3(24, 20, 30)) { $0.y < -0.6 ? 1 : 0 }
        ball(SIMD3(0, -4, 70), SIMD3(18, 17, 17)) { _ in 0 }
        for x in [Float(-11), 11] { ball(SIMD3(x, -2, 90), SIMD3(5, 4, 12)) { _ in 2 } }
        ball(SIMD3(0, -22, 68), SIMD3(5, 5, 4)) { _ in 3 }
        for x in [Float(-13), 13] { ball(SIMD3(x, -14, 5), SIMD3(8, 12, 5)) { _ in 2 } }
        ball(SIMD3(0, 26, 20), SIMD3(5, 16, 5)) { $0.y > 0.2 ? 3 : 0 }
        return (mesh, faces)
    }

    private let paints: [SIMD3<Float>] = [SIMD3(240, 130, 30), SIMD3(245, 225, 180), SIMD3(40, 90, 200), SIMD3(30, 30, 32)]

    /// Draws a photo with light from one side, a colored background and a slightly wrong cutout.
    private func photo(_ mesh: Mesh, _ faces: [UInt8], _ pose: PhotoPose, side: Int = 420) -> ObjectPhoto {
        let stage = PhotoStage(mesh)!
        var pose = pose
        pose.size = 0.8
        let (seen, depth) = stage.drawn(pose, stage.seen(pose), side: side)
        _ = depth
        var rgba = [UInt8](repeating: 255, count: side * side * 4), mask = [UInt8](repeating: 0, count: side * side), dice = SystemRandomNumberGenerator()
        let sun = SIMD3<Float>(-0.5, -0.6, 0.62)
        for at in seen.indices {
            var color = SIMD3<Float>(120, 140, 120)
            if seen[at] >= 0 {
                let face = Int(seen[at])
                color = paints[Int(faces[face])] * (0.45 + 0.6 * max(0, (stage.normals[face] * sun).sum()))
                mask[at] = 255
            }
            for c in 0..<3 { rgba[at * 4 + c] = UInt8(min(255, max(0, color[c] + Float.random(in: -6...6, using: &dice)))) }
        }
        // The cutout is two pixels too small on one side.
        for at in stride(from: seen.count - 1, through: 2, by: -1) where mask[at - 2] == 0 { mask[at] = 0 }
        // And it leaves a hole in the middle.
        for y in side / 2..<side / 2 + 40 { for x in side / 2 - 20..<side / 2 + 20 { mask[y * side + x] = 0 } }
        return ObjectPhoto(rgba: rgba, mask: mask, width: side, height: side)!
    }

    func testFindsTheViewAndPutsTheColorsOn() throws {
        let (mesh, faces) = figure()
        for (turn, rise, near) in [(Float(25), Float(15), Float(0.2)), (-40, 30, 0.3), (0, 5, 0.1), (160, 25, 0.2)] {
            var truth = PhotoPose(turn: turn, rise: rise)
            truth.near = near
            let shot = photo(mesh, faces, truth), began = Date()
            let found = try XCTUnwrap(PhotoFinder(mesh, shot)).poses(), time = Date().timeIntervalSince(began)
            let off = found.map { $0.angle(to: truth) }
            let painted = try XCTUnwrap(FileColors.from(shot, on: mesh, pose: found[0]))
            // The model's true color for each found one, by what they mostly cover.
            var table = [Float](repeating: 0, count: painted.colors.hexes.count * 4), whole: Float = 0
            for (at, t) in mesh.triangles.enumerated() { let area = mesh.area(of: t); whole += area; table[Int(painted.colors.faces[at]) * 4 + Int(faces[at])] += area }
            let right = (0..<painted.colors.hexes.count).reduce(Float(0)) { $0 + table[($1 * 4)..<($1 * 4 + 4)].max()! }
            print("Photo: turn \(turn) rise \(rise): off by \(off), match \(found[0].match), \(String(format: "%.1f", time)) s, colors \(painted.colors.hexes), seen \(painted.seen), right \(right / whole)")
            XCTAssertLessThan(off[0], 8)
            XCTAssertGreaterThan(right / whole, 0.85)
        }
    }
}
