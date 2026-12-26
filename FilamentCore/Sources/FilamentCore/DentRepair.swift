import Foundation

public extension Mesh {
    /// Reshapes the surface around one triangle so it carries on the curve of what surrounds it.
    /// Only points move, so triangles keep their order. Nil when the area is too large or too small to repair.
    func repaired(around triangle: Int, radius: Float) -> Mesh? {
        guard triangles.indices.contains(triangle), radius > 0 else { return nil }
        let start = triangles[triangle]
        let center = (points[Int(start.x)] + points[Int(start.y)] + points[Int(start.z)]) / 3

        let (around, order) = spread(from: start, center: center, radius: radius)
        let inside = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        guard order.count >= 3, order.count <= 20_000 else { return nil }
        var rows: [Int] = order, seen = Set(order)
        for point in order { for next in around[point] ?? [] where seen.insert(next).inserted { rows.append(next) } }
        guard rows.count > order.count else { return nil }

        // Least bending: every point should sit where its neighbors' average says, also along the rim, which makes the edge blend in.
        // `fixed` is what the points outside the area add to each row, and `inner` lists the ones that may move.
        var inner: [[(at: Int, weight: Double)]] = [], fixed: [SIMD3<Double>] = []
        for row in rows {
            let neighbors = around[row] ?? [], share = -1 / Double(neighbors.count)
            var moving: [(Int, Double)] = [], still = SIMD3<Double>.zero
            for (point, weight) in [(row, 1.0)] + neighbors.sorted().map({ ($0, share) }) {
                if let at = inside[point] { moving.append((at, weight)) } else { still += SIMD3<Double>(points[point]) * weight }
            }
            inner.append(moving)
            fixed.append(still)
        }
        func bend(_ x: [SIMD3<Double>], plus extra: Bool) -> [SIMD3<Double>] {
            inner.indices.map { row in inner[row].reduce(extra ? fixed[row] : .zero) { $0 + x[$1.at] * $1.weight } }
        }
        func pull(_ y: [SIMD3<Double>]) -> [SIMD3<Double>] {
            var result = [SIMD3<Double>](repeating: .zero, count: order.count)
            for row in inner.indices { for (at, weight) in inner[row] { result[at] += y[row] * weight } }
            return result
        }
        func dot(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> SIMD3<Double> { zip(a, b).reduce(.zero) { $0 + $1.0 * $1.1 } }

        // Conjugate gradients, for x, y and z side by side.
        var x = order.map { SIMD3<Double>(points[$0]) }
        var left = pull(bend(x, plus: true)).map { -$0 }, step = left, size = dot(left, left)
        let goal = max(size.max(), 1e-30) * 1e-12
        for _ in 0..<min(3000, order.count * 4) where size.max() > goal {
            let moved = pull(bend(step, plus: false)), down = dot(step, moved)
            var length = SIMD3<Double>.zero
            for axis in 0..<3 where down[axis] > 0 { length[axis] = size[axis] / down[axis] }
            for at in x.indices { x[at] += step[at] * length; left[at] -= moved[at] * length }
            let next = dot(left, left)
            var keep = SIMD3<Double>.zero
            for axis in 0..<3 where size[axis] > 0 { keep[axis] = next[axis] / size[axis] }
            for at in step.indices { step[at] = left[at] + step[at] * keep }
            size = next
        }
        guard x.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        var result = self
        for (at, point) in order.enumerated() { result.points[point] = SIMD3<Float>(x[at]) }
        return result
    }

    /// Follows the surface out from a triangle, so the far side of a thin part isn't included.
    /// Also returns each nearby point's neighbors.
    private func spread(from start: SIMD3<UInt32>, center: SIMD3<Float>, radius: Float) -> (around: [Int: Set<Int>], order: [Int]) {
        var around: [Int: Set<Int>] = [:]
        for t in triangles {
            let corners = [Int(t.x), Int(t.y), Int(t.z)]
            // A little wider than the area itself, because the rim's neighbors count too.
            guard corners.contains(where: { distance(points[$0], center) < radius * 1.5 }) else { continue }
            for a in corners { for b in corners where a != b { around[a, default: []].insert(b) } }
        }
        var order: [Int] = [], seen: Set<Int> = [], queue: [Int] = []
        for point in [Int(start.x), Int(start.y), Int(start.z)] where seen.insert(point).inserted { order.append(point); queue.append(point) }
        while let point = queue.popLast() {
            for next in around[point] ?? [] where !seen.contains(next) && distance(points[next], center) < radius {
                seen.insert(next)
                order.append(next)
                queue.append(next)
            }
        }
        return (around, order)
    }

    private func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { ((a - b) * (a - b)).sum().squareRoot() }
}
