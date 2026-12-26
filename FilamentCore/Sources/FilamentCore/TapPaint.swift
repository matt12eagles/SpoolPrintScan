import Foundation

/// How far a tap colors a model.
public enum PaintReach: Equatable, Sendable {
    /// From the tapped spot until the surface bends more than this many degrees from one triangle to the next.
    case surface(bend: Float)
    /// Everything that hangs together with the tapped spot.
    case piece
    /// A round spot, with its radius in millimeters at the current size.
    case spot(radius: Float)
}

extension Mesh {
    /// The triangles a tap on `start` reaches.
    func reached(from start: Int, _ reach: PaintReach, at point: SIMD3<Float> = .zero) -> [Int] {
        guard triangles.indices.contains(start) else { return [] }
        // The triangles around each point, one list after the other.
        var first = [Int32](repeating: 0, count: points.count + 1)
        for t in triangles { for corner in 0..<3 { first[Int(t[corner]) + 1] += 1 } }
        for at in 1..<first.count { first[at] += first[at - 1] }
        var next = first, around = [Int32](repeating: 0, count: triangles.count * 3)
        for (face, t) in triangles.enumerated() { for corner in 0..<3 { around[Int(next[Int(t[corner])])] = Int32(face); next[Int(t[corner])] += 1 } }

        func normal(_ face: Int) -> SIMD3<Float> {
            let t = triangles[face], a = points[Int(t.x)], u = points[Int(t.y)] - a, v = points[Int(t.z)] - a
            let n = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x), length = (n * n).sum().squareRoot()
            return length > 1e-9 ? n / length : .zero
        }
        let bend: Float = if case .surface(let degrees) = reach { cos(min(180, max(0, degrees)) * .pi / 180) - 1e-4 } else { -2 }
        var seen = [Bool](repeating: false, count: triangles.count), queue = [(face: start, normal: normal(start))], at = 0
        let facing = queue[0].normal
        seen[start] = true
        while at < queue.count {
            let (face, own) = queue[at], t = triangles[face]
            at += 1
            for corner in 0..<3 {
                let a = t[corner], b = t[(corner + 1) % 3]
                for slot in first[Int(a)]..<first[Int(a) + 1] {
                    let other = Int(around[Int(slot)])
                    guard !seen[other] else { continue }
                    let o = triangles[other]
                    guard o.x == b || o.y == b || o.z == b else { continue }
                    var way = normal(other)
                    // A triangle too thin to face anywhere passes on the direction it was reached from.
                    if way == .zero { way = own }
                    if own != .zero, (own * way).sum() < bend { continue }
                    if case .spot(let radius) = reach {
                        let middle = (points[Int(o.x)] + points[Int(o.y)] + points[Int(o.z)]) / 3 - point
                        // Not around an edge to the back of a thin wall.
                        guard (middle * middle).sum() <= radius * radius, (facing * way).sum() > -0.3 else { continue }
                    }
                    seen[other] = true
                    queue.append((other, way))
                }
            }
        }
        return queue.map(\.face)
    }

    /// The same surface with smaller triangles where the edge of a round spot runs, so the spot comes out round.
    /// `origin` names the old triangle each new one is part of, and `middles` the two points each new point lies between.
    func refined(around point: SIMD3<Float>, radius: Float) -> (mesh: Mesh, origin: [Int], middles: [SIMD2<UInt32>]) {
        var result = self, origin = Array(triangles.indices), middles: [SIMD2<UInt32>] = []
        let limit = max(0.2, radius / 12), wide = radius * radius
        for _ in 0..<14 {
            func key(_ a: UInt32, _ b: UInt32) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }
            var cuts: [UInt64: UInt32] = [:]
            for t in result.triangles {
                let p = (0..<3).map { result.points[Int(t[$0])] }
                let long = (0..<3).map { let d = p[($0 + 1) % 3] - p[$0]; return (d * d).sum() }.max()!
                guard long > limit * limit, p.contains(where: { let d = $0 - point; return (d * d).sum() > wide }), FileColors.gap(point, p[0], p[1], p[2]) < wide else { continue }
                // Only the long edges, so that thin triangles become rounder.
                for corner in 0..<3 {
                    let d = p[(corner + 1) % 3] - p[corner]
                    if (d * d).sum() > max(limit * limit, long / 4) * 0.999 { cuts[key(t[corner], t[(corner + 1) % 3])] = 0 }
                }
            }
            guard !cuts.isEmpty else { break }
            for edge in cuts.keys.sorted() {
                let a = UInt32(edge >> 32), b = UInt32(edge & 0xFFFF_FFFF)
                cuts[edge] = UInt32(result.points.count)
                result.points.append((result.points[Int(a)] + result.points[Int(b)]) / 2)
                if !colors.isEmpty { result.colors.append(result.colors[Int(a)]) }
                middles.append(SIMD2(a, b))
            }
            var triangles: [SIMD3<UInt32>] = [], from: [Int] = []
            triangles.reserveCapacity(result.triangles.count + cuts.count * 2)
            from.reserveCapacity(result.triangles.count + cuts.count * 2)
            for (face, t) in result.triangles.enumerated() {
                let cut = [cuts[key(t.x, t.y)], cuts[key(t.y, t.z)], cuts[key(t.z, t.x)]]
                func add(_ a: UInt32, _ b: UInt32, _ c: UInt32) { triangles.append(SIMD3(a, b, c)); from.append(origin[face]) }
                switch cut.compactMap({ $0 }).count {
                case 0: add(t.x, t.y, t.z)
                case 1:
                    let at = cut.firstIndex { $0 != nil }!, m = cut[at]!, a = t[at], b = t[(at + 1) % 3], c = t[(at + 2) % 3]
                    add(a, m, c); add(m, b, c)
                case 2:
                    // `a` is the corner between the two cut edges.
                    let whole = cut.firstIndex { $0 == nil }!, b = t[whole], c = t[(whole + 1) % 3], a = t[(whole + 2) % 3]
                    let toC = cut[(whole + 1) % 3]!, toB = cut[(whole + 2) % 3]!
                    add(a, toB, toC); add(toB, b, c); add(toB, c, toC)
                default:
                    let (a, b, c) = (cut[0]!, cut[1]!, cut[2]!)
                    add(t.x, a, c); add(a, t.y, b); add(c, b, t.z); add(a, b, c)
                }
            }
            result.triangles = triangles
            origin = from
        }
        return (result, origin, middles)
    }
}
