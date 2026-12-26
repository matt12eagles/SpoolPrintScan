import XCTest
@testable import FilamentCore

final class BlendTests: XCTestCase {
    /// An egg that isn't the same all around, with bumps and one dent.
    private func egg(sides: Int, noise: Float = 0, seed: Float = 0, dentAt: SIMD3<Float>? = nil) -> Mesh {
        let rings = sides / 2
        var mesh = Mesh()
        for ring in 0...rings {
            for side in 0..<sides {
                let up = Float(ring) / Float(rings) * .pi, a = Float(side) / Float(sides) * 2 * .pi
                let way = SIMD3(sin(up) * cos(a), sin(up) * sin(a), -cos(up))
                var p = way * SIMD3(40, 30, 60) * (1 + 0.12 * sin(3 * a) * sin(up) + 0.05 * way.x)
                p += way * noise * sin(p.x * 0.31 + seed) * cos(p.z * 0.23 + seed * 2)
                if let dentAt {
                    let gap = p - dentAt, far = (gap * gap).sum()
                    p -= way * 5 * exp(-far / 90)
                }
                mesh.points.append(p)
            }
        }
        for ring in 0..<rings {
            for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), up = UInt32(sides)
                mesh.triangles += [SIMD3(a, b, b + up), SIMD3(a, b + up, a + up)]
            }
        }
        return mesh.welded()
    }

    private func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let gap = a - b
        return (gap * gap).sum().squareRoot()
    }

    private func turned(_ mesh: Mesh, _ angle: Float, _ shift: SIMD3<Float>) -> Mesh {
        mesh.turned { SIMD3($0.x * cos(angle) - $0.y * sin(angle), $0.x * sin(angle) + $0.y * cos(angle), $0.z) + shift }
    }

    func testAligningFindsTheTurnAndShift() throws {
        let target = egg(sides: 64), start = egg(sides: 50), other = turned(start, 0.05, SIMD3(2, -1.5, 1))
        let back = other.aligned(to: try XCTUnwrap(SurfaceGrid(target)))
        let worst = zip(back.points, start.points).map { a, b in distance(a, b) }.max()!
        XCTAssertLessThan(worst, 0.35)
    }

    func testBlendingRemovesADentThatOneBuildHasAndMarksIt() throws {
        let dent = SIMD3<Float>(40, 0, 0)
        let base = egg(sides: 56, noise: 0.2, dentAt: dent)
        var others: [Mesh] = []
        for build in 1...4 {
            let other = egg(sides: 44 + build * 4, noise: 0.2, seed: Float(build)), shift = SIMD3<Float>(Float(build) * 0.4, -0.5, 0.3)
            others.append(turned(other, Float(build) * 0.01, shift))
        }
        let (mesh, doubt) = base.blended(with: others)
        XCTAssertEqual(mesh.triangles, base.triangles)
        XCTAssertEqual(doubt.count, mesh.points.count)
        let truth = try XCTUnwrap(SurfaceGrid(egg(sides: 90))), normals = mesh.pointNormals()
        func errors(_ mesh: Mesh) -> [Float] {
            var found: [Float] = []
            for (point, normal) in zip(mesh.points, normals) { if let gap = truth.crossing(from: point, along: normal, within: 10) { found.append(abs(gap)) } }
            return found.sorted()
        }
        XCTAssertGreaterThan(errors(base).last!, 3)
        XCTAssertLessThan(errors(mesh).last!, 1)
        XCTAssertGreaterThan(errors(mesh).count, mesh.points.count * 9 / 10)
    }

    func testDoubtIsHighestWhereBuildsDisagree() throws {
        let dent = SIMD3<Float>(40, 0, 0)
        let base = egg(sides: 56, noise: 0.1)
        var others: [Mesh] = []
        for build in 1...5 { others.append(egg(sides: 44 + build * 4, noise: 0.1, seed: Float(build), dentAt: build % 2 == 0 ? nil : dent)) }
        let (mesh, doubt) = base.blended(with: others)
        let top = try XCTUnwrap(doubt.firstIndex(of: doubt.max() ?? 0))
        XCTAssertLessThan(distance(base.points[top], dent), 25)
        let edit = ModelEdit(name: "Egg", mesh: mesh, doubt: doubt)
        XCTAssertTrue(edit.knowsDoubt)
        let marked = try XCTUnwrap(edit.markingDoubt(on: edit.original))
        XCTAssertGreaterThan(marked.colors[top].x, marked.colors[top].z)
        XCTAssertNil(edit.markingDoubt(on: egg(sides: 20)))
        let saved = BlendedScan(mesh: marked, doubt: doubt, builds: 6)
        let read = try PropertyListDecoder().decode(BlendedScan.self, from: PropertyListEncoder().encode(saved))
        XCTAssertEqual(read.mesh, marked)
        XCTAssertEqual(read.doubt, doubt)
    }
}
