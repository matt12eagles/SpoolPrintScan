import XCTest
@testable import FilamentCore

final class DetailTests: XCTestCase {
    private let radius: Float = 30

    /// A ball with rows of small bumps, and blotches of color to line photos up with.
    private func bump(_ way: SIMD3<Float>) -> Float {
        let turn = atan2(way.y, way.x), up = asin(max(-1, min(1, way.z)))
        return 0.25 * cos(turn * 30) * cos(up * 30) * max(0, 1 - abs(up) / 0.9)
    }
    private func shade(_ way: SIMD3<Float>) -> Float { 120 + 25 * sin(way.x * 37 + way.y * 11) + 25 * sin(way.y * 41 - way.z * 23) + 20 * sin(way.z * 53 + way.x * 17) }

    private func ball() -> Mesh {
        var mesh = Mesh()
        let rings = 72, sides = 144
        for ring in 0...rings { for side in 0..<sides {
            let up = Float(ring) / Float(rings) * .pi, turn = Float(side) / Float(sides) * 2 * .pi
            mesh.points.append(SIMD3(sin(up) * cos(turn), sin(up) * sin(turn), -cos(up)) * radius)
        } }
        for ring in 0..<rings { for side in 0..<sides {
            let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), up = UInt32(sides)
            mesh.triangles += [SIMD3(a, b, b + up), SIMD3(a, b + up, a + up)]
        } }
        mesh = mesh.welded().split()
        mesh.points = mesh.points.map { unit($0) * radius }
        mesh.colors = mesh.points.map { SIMD3(repeating: UInt8(shade(unit($0)))) }
        return mesh
    }

    /// The distance along a photo's ray to the bumpy ball, nil past its edge.
    private func hit(_ from: SIMD3<Float>, _ ray: SIMD3<Float>) -> SIMD3<Float>? {
        let b = dot(from, ray), inside = b * b - dot(from, from) + radius * radius
        guard inside > 0 else { return nil }
        var t = -b - inside.squareRoot()
        for _ in 0..<4 { let p = from + ray * t, way = unit(p); t += (dot(p, p).squareRoot() - radius - bump(way)) / max(0.3, -dot(way, ray)) }
        return from + ray * t
    }

    func testRaisesDetailsThatOnlyThePhotosShow() throws {
        let mesh = ball(), width = 820, height = 720, focal: Float = 2400, middle = SIMD2<Float>(410, 360)
        var sharpener = try XCTUnwrap(DetailSharpener(mesh))
        for turn in stride(from: Float(-0.4), through: 0.4, by: 0.4) {
            let away = unit(SIMD3(cos(turn), sin(turn), 0.15)), right = unit(cross(SIMD3(0, 0, 1), away)), up = cross(away, right), place = away * 220
            func ray(_ x: Float, _ y: Float) -> SIMD3<Float> { unit(right * ((x - middle.x) / focal) - up * ((y - middle.y) / focal) - away) }
            var rgba = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height { for x in 0..<width {
                // The camera is really 5 and -4 pixels off from where it says it is.
                let value = hit(place, ray(Float(x) + 0.5 - 5, Float(y) + 0.5 + 4)).map { UInt8(max(0, min(255, shade(unit($0)) * 0.8))) } ?? 200
                for c in 0..<3 { rgba[(y * width + x) * 4 + c] = value }
            } }
            let photo = try XCTUnwrap(ScanPhoto(rgba: rgba, width: width, height: height, right: right, up: up, back: away, place: place, focal: focal, middle: middle))
            try sharpener.add(photo) { tile in
                var answer = [Float](repeating: 0, count: DetailSharpener.inputWidth * DetailSharpener.inputHeight)
                for v in 0..<DetailSharpener.inputHeight { for u in 0..<DetailSharpener.inputWidth {
                    let x = Float(tile.x) + (Float(u) + 0.5) / 2 - 5, y = Float(tile.y) + (Float(v) + 0.5) / 2 + 4
                    // A guess with an unknown scale and a broad mistake, as the picture model gives.
                    let far = hit(place, ray(x, y)).map { dot(place - $0, away) } ?? 260
                    answer[v * DetailSharpener.inputWidth + u] = 900 / far + 2 + 0.05 * sin(x / 170)
                } }
                return answer
            }
        }
        XCTAssertEqual(sharpener.used, 3)
        let began = Date(), (result, moved) = sharpener.sharpened()
        var both: Float = 0, own: Float = 0, wanted: Float = 0, most: Float = 0
        for (at, point) in mesh.points.enumerated() {
            let way = unit(point)
            most = max(most, abs(moved[at]))
            guard way.x > 0.8, abs(way.y) < 0.4, abs(way.z) < 0.3 else { if way.x < 0 { XCTAssertEqual(moved[at], 0) }; continue }
            both += moved[at] * bump(way); own += moved[at] * moved[at]; wanted += bump(way) * bump(way)
        }
        print("Detail: alike \(both / (own * wanted).squareRoot()), strength \(both / wanted), most \(most) mm, \(mesh.points.count) points, solved in \(Date().timeIntervalSince(began)) s")
        XCTAssertGreaterThan(both / (own * wanted).squareRoot(), 0.9)
        XCTAssertEqual(both / wanted, 0.9, accuracy: 0.25)
        XCTAssertEqual(result.triangles, mesh.triangles)
        XCTAssertTrue(result.isClosed)
        XCTAssertTrue(DetailSharpener.isBelievable(moved))
        XCTAssertFalse(DetailSharpener.isBelievable(moved + [13.6]))
        XCTAssertFalse(DetailSharpener.isBelievable(moved + [.nan]))
        XCTAssertFalse(DetailSharpener.isBelievable(moved.map { $0 + 1.5 }))
    }

    func testSmoothsAlongTheSurface() {
        let mesh = ball(), surface = SurfaceMath(mesh)
        XCTAssertEqual(surface.areas.reduce(0, +), 4 * .pi * radius * radius, accuracy: 30)
        let even = surface.smooth([Float](repeating: 3, count: mesh.points.count), 5)
        XCTAssertEqual(even.min()!, 3, accuracy: 0.01)
        XCTAssertEqual(even.max()!, 3, accuracy: 0.01)
    }

    /// Real scans have triangles that are almost flat lines. Those must not make the answer grow without end.
    func testStaysCalmWithFlatTriangles() {
        var mesh = ball()
        for at in stride(from: 0, to: mesh.triangles.count, by: 97) {
            let t = mesh.triangles[at], a = mesh.points[Int(t.x)], b = mesh.points[Int(t.y)], c = mesh.points[Int(t.z)], new = UInt32(mesh.points.count)
            // A new corner right beside the middle of one side.
            let middle = (a + b) / 2
            mesh.points.append(middle + (c - middle) * 0.002)
            mesh.colors.append(mesh.colors[Int(t.x)])
            mesh.triangles[at] = SIMD3(t.x, t.y, new)
            mesh.triangles += [SIMD3(t.y, t.z, new), SIMD3(t.z, t.x, new)]
        }
        mesh = mesh.split()
        let surface = SurfaceMath(mesh), mixed = mesh.points.map { sin($0.x * 5) * cos($0.z * 7) }
        for reach in [Float(2), 5] { XCTAssertLessThan(surface.smooth(mixed, reach).map(abs).max()!, 1.05) }
        let slopes = surface.normals.indices.map { at -> SIMD3<Float> in
            let n = surface.normals[at], way = SIMD3<Float>(0, 0, 0.4 * cos(mesh.points[at].z * 2))
            return way - n * dot(way, n)
        }
        let heights = surface.heights(slopes, reach: 5).map(abs).max()!
        print("Flat triangles: highest \(heights) mm")
        XCTAssertLessThan(heights, 0.5)
    }
}
