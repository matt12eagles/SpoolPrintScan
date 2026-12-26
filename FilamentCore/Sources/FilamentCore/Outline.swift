import Foundation

/// Turns flat outlines, such as letters, into solids.
enum Outline {
    typealias Point = SIMD2<Double>

    /// Raises the shape drawn by closed loops that don't cross. A loop inside another one is a hole, and a loop inside that is solid again.
    static func solid(_ loops: [[Point]], depth: Double) -> Mesh? {
        let loops = loops.map(cleaned).filter { $0.count > 2 && abs(area($0)) > 1e-9 }
        let holders = loops.indices.map { at in loops.indices.filter { $0 != at && contains(loops[$0], loops[at][0]) } }
        var result = Mesh()
        for outer in loops.indices where holders[outer].count % 2 == 0 {
            let holes = loops.indices.filter { holders[$0].count == holders[outer].count + 1 && holders[$0].contains(outer) }
            let rings = [area(loops[outer]) > 0 ? loops[outer] : loops[outer].reversed()] + holes.map { area(loops[$0]) < 0 ? loops[$0] : loops[$0].reversed() }
            result.append(raised(rings, depth))
        }
        return result.triangles.isEmpty ? nil : result
    }

    private static func raised(_ rings: [[Point]], _ depth: Double) -> Mesh {
        let flat = rings.flatMap { $0 }, count = UInt32(flat.count)
        var mesh = Mesh(points: [0, depth].flatMap { z in flat.map { SIMD3(Float($0.x), Float($0.y), Float(z)) } })
        for t in triangulated(rings) {
            mesh.triangles.append(t &+ SIMD3(repeating: count))
            mesh.triangles.append(SIMD3(t.x, t.z, t.y))
        }
        var start: UInt32 = 0
        for ring in rings {
            let size = UInt32(ring.count)
            for at in 0..<size {
                let a = start + at, b = start + (at + 1) % size
                mesh.triangles.append(SIMD3(a, b, b + count))
                mesh.triangles.append(SIMD3(a, b + count, a + count))
            }
            start += size
        }
        return mesh
    }

    /// Cuts the first ring, minus the others, into triangles that use only the given corners.
    static func triangulated(_ rings: [[Point]]) -> [SIMD3<UInt32>] {
        let points = rings.flatMap { $0 }
        var starts: [Int] = []
        _ = rings.reduce(0) { starts.append($0); return $0 + $1.count }
        var loop = Array(0..<rings[0].count)
        // Join each hole to the outside with a cut, which leaves one loop. The rightmost holes go first.
        var waiting = rings.indices.dropFirst().map { ring in Array(starts[ring]..<(starts[ring] + rings[ring].count)) }
            .sorted { $0.map { points[$0].x }.max()! > $1.map { points[$0].x }.max()! }
        while !waiting.isEmpty {
            let hole = waiting.removeFirst()
            let first = hole.indices.max { points[hole[$0]].x < points[hole[$1]].x }!
            let from = points[hole[first]]
            let walls = ([loop, hole] + waiting).flatMap { ring in ring.indices.map { (points[ring[$0]], points[ring[($0 + 1) % ring.count]]) } }
            let near = loop.indices.sorted { distance(points[loop[$0]], from) < distance(points[loop[$1]], from) }
            let to = near.first { at in
                let end = points[loop[at]]
                return opens(points, loop, at, toward: from) && !walls.contains { crosses(from, end, $0.0, $0.1) }
            } ?? near[0]
            loop.insert(contentsOf: Array(hole[first...]) + Array(hole[...first]) + [loop[to]], at: to + 1)
        }
        var triangles: [SIMD3<UInt32>] = []
        while loop.count > 3 {
            var ear: Int?, flat: Int?, bent: Int?
            for at in loop.indices {
                let a = points[loop[(at + loop.count - 1) % loop.count]], b = points[loop[at]], c = points[loop[(at + 1) % loop.count]]
                let turn = cross(b - a, c - a)
                if turn < -1e-12 { continue }
                if turn <= 1e-12 { flat = flat ?? at; continue }
                bent = bent ?? at
                let blocked = loop.contains { id in
                    let p = points[id]
                    return p != a && p != b && p != c && cross(b - a, p - a) >= 0 && cross(c - b, p - b) >= 0 && cross(a - c, p - c) >= 0
                }
                if !blocked { ear = at; break }
            }
            let at = ear ?? flat ?? bent ?? 0
            triangles.append(SIMD3(UInt32(loop[(at + loop.count - 1) % loop.count]), UInt32(loop[at]), UInt32(loop[(at + 1) % loop.count])))
            loop.remove(at: at)
        }
        triangles.append(SIMD3(UInt32(loop[0]), UInt32(loop[1]), UInt32(loop[2])))
        return triangles
    }

    private static func cross(_ a: Point, _ b: Point) -> Double { a.x * b.y - a.y * b.x }
    private static func distance(_ a: Point, _ b: Point) -> Double { let d = a - b; return (d * d).sum() }

    static func area(_ loop: [Point]) -> Double {
        loop.indices.reduce(0) { $0 + cross(loop[$1], loop[($1 + 1) % loop.count]) } / 2
    }

    private static func cleaned(_ loop: [Point]) -> [Point] {
        var result: [Point] = []
        for point in loop where result.last.map({ distance($0, point) > 1e-8 }) ?? true { result.append(point) }
        while result.count > 1, distance(result[0], result[result.count - 1]) <= 1e-8 { result.removeLast() }
        return result
    }

    private static func contains(_ loop: [Point], _ p: Point) -> Bool {
        var inside = false
        for at in loop.indices {
            let a = loop[at], b = loop[(at + 1) % loop.count]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
        }
        return inside
    }

    /// True when the corner of the loop faces `p`, so a cut from it runs through the inside.
    private static func opens(_ points: [Point], _ loop: [Int], _ at: Int, toward p: Point) -> Bool {
        let a = points[loop[(at + loop.count - 1) % loop.count]], b = points[loop[at]], c = points[loop[(at + 1) % loop.count]]
        let left = cross(b - a, p - b) > 0, right = cross(c - b, p - b) > 0
        return cross(b - a, c - b) >= 0 ? left && right : left || right
    }

    private static func crosses(_ a: Point, _ b: Point, _ c: Point, _ d: Point) -> Bool {
        if a == c || a == d || b == c || b == d { return false }
        return cross(b - a, c - a) * cross(b - a, d - a) <= 0 && cross(d - c, a - c) * cross(d - c, b - c) <= 0
    }
}
