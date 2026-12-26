import Dispatch
import Foundation

/// Runs over a range in pieces on all processor cores.
func inParallel(_ count: Int, _ work: @Sendable (Range<Int>) -> Void) {
    let pieces = min(16, max(1, count / 4000))
    DispatchQueue.concurrentPerform(iterations: pieces) { work(count * $0 / pieces..<count * ($0 + 1) / pieces) }
}

/// Memory that several threads write, each to a part of its own.
struct Shared<Value>: @unchecked Sendable { let base: UnsafeMutablePointer<Value> }

/// Smoothing and slopes on a model's surface, with distances measured along it.
struct SurfaceMath: Sendable {
    let points: [SIMD3<Float>], triangles: [SIMD3<UInt32>], normals: [SIMD3<Float>]
    /// The share of the surface that belongs to each point, in mm².
    let areas: [Float]
    /// The neighbors of point i are `next[start[i]..<start[i + 1]]`, with how strongly each is tied to it.
    private let start: [Int32], next: [Int32], ties: [Float], whole: [Float]

    init(_ mesh: Mesh) {
        let points = mesh.points, triangles = mesh.triangles
        var areas = [Float](repeating: 0, count: points.count), normals = [SIMD3<Float>](repeating: .zero, count: points.count), counts = [Int32](repeating: 0, count: points.count + 1)
        for t in triangles {
            let normal = cross(points[Int(t.y)] - points[Int(t.x)], points[Int(t.z)] - points[Int(t.x)]), area = dot(normal, normal).squareRoot() / 2
            for corner in 0..<3 { areas[Int(t[corner])] += area / 3; normals[Int(t[corner])] += normal; counts[Int(t[corner]) + 1] += 2 }
        }
        for at in 1..<counts.count { counts[at] += counts[at - 1] }
        var fill = counts, next = [Int32](repeating: 0, count: Int(counts.last!)), ties = [Float](repeating: 0, count: next.count), whole = [Float](repeating: 0, count: points.count)
        for t in triangles {
            // The cotangents of the three angles. Slivers are kept from taking over.
            var bends = SIMD3<Float>.zero
            for corner in 0..<3 {
                let k = points[Int(t[corner])], u = points[Int(t[(corner + 1) % 3])] - k, v = points[Int(t[(corner + 2) % 3])] - k
                let n = cross(u, v), size = dot(n, n).squareRoot()
                bends[corner] = size > 0 ? min(20, dot(u, v) / size) : 0
            }
            // Only the widest angle can have a negative one. If the others were cut, it has to shrink with them, or the sums below have no smallest answer and solving them runs away.
            for corner in 0..<3 where bends[corner] < 0 {
                let a = max(0, bends[(corner + 1) % 3]), b = max(0, bends[(corner + 2) % 3])
                bends[corner] = a + b > 0 ? max(bends[corner], -a * b / (a + b)) : 0
            }
            for corner in 0..<3 {
                // Half the cotangent of the angle across the side from i to j.
                let i = Int(t[corner]), j = Int(t[(corner + 1) % 3]), tie = bends[(corner + 2) % 3] / 2
                for (a, b) in [(i, j), (j, i)] { next[Int(fill[a])] = Int32(b); ties[Int(fill[a])] = tie; fill[a] += 1; whole[a] += tie }
            }
        }
        self.points = points
        self.triangles = triangles
        self.normals = normals.map(unit)
        self.areas = areas
        self.start = counts
        self.next = next
        self.ties = ties
        self.whole = whole
    }

    /// Blurs up to four values per point over `reach` millimeters.
    func smooth(_ values: [SIMD4<Float>], _ reach: Float) -> [SIMD4<Float>] {
        solve(areas, reach * reach / 2, zip(values, areas).map { $0 * $1 }, from: values)
    }

    func smooth(_ values: [Float], _ reach: Float) -> [Float] { smooth(values.map { SIMD4($0, 0, 0, 0) }, reach).map(\.x) }

    /// The heights whose slopes come closest to the given uphill ones. Relief much wider than `reach` is held back.
    func heights(_ slopes: [SIMD3<Float>], reach: Float) -> [Float] {
        var pull = [SIMD4<Float>](repeating: .zero, count: points.count)
        for t in triangles {
            let a = points[Int(t.x)], normal = unit(cross(points[Int(t.y)] - a, points[Int(t.z)] - a))
            let slope = (slopes[Int(t.x)] + slopes[Int(t.y)] + slopes[Int(t.z)]) / 3
            for corner in 0..<3 {
                let across = points[Int(t[(corner + 2) % 3])] - points[Int(t[(corner + 1) % 3])]
                pull[Int(t[corner])].x += dot(cross(normal, across), slope) / 2
            }
        }
        return solve(areas.map { $0 / (reach * reach) }, 1, pull, from: [SIMD4<Float>](repeating: .zero, count: points.count)).map(\.x)
    }

    /// Solves (weights + stiffness · L) x = goal by conjugate gradients, four values side by side.
    private func solve(_ weights: [Float], _ stiffness: Float, _ goal: [SIMD4<Float>], from first: [SIMD4<Float>]) -> [SIMD4<Float>] {
        let count = points.count
        // Points without any surface keep what they have.
        let own = (0..<count).map { max(1e-9, weights[$0] + stiffness * whole[$0]) }
        var x = first, left = goal, step = first, moved = [SIMD4<Float>](repeating: .zero, count: count)
        func apply(_ input: [SIMD4<Float>], _ output: inout [SIMD4<Float>]) {
            output.withUnsafeMutableBufferPointer { buffer in
                let out = Shared(base: buffer.baseAddress!)
                inParallel(count) { range in
                    input.withUnsafeBufferPointer { input in start.withUnsafeBufferPointer { start in next.withUnsafeBufferPointer { next in ties.withUnsafeBufferPointer { ties in
                        for i in range {
                            var sum = SIMD4<Float>.zero
                            for at in Int(start[i])..<Int(start[i + 1]) { sum += input[Int(next[at])] * ties[at] }
                            out.base[i] = input[i] * own[i] - sum * stiffness
                        }
                    } } } }
                }
            }
        }
        func inner(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>], scaled: Bool = false) -> SIMD4<Double> {
            var sum = SIMD4<Double>.zero
            for at in 0..<count { let part = a[at] * b[at]; sum += SIMD4<Double>(scaled ? part / own[at] : part) }
            return sum
        }
        apply(x, &moved)
        for at in 0..<count { left[at] = goal[at] - moved[at]; step[at] = left[at] / own[at] }
        var size = inner(left, left, scaled: true)
        let limit = inner(goal, goal, scaled: true) * 1e-9
        for _ in 0..<2000 {
            guard (0..<4).contains(where: { size[$0] > limit[$0] && size[$0] > 1e-20 }) else { break }
            apply(step, &moved)
            let down = inner(step, moved)
            var length = SIMD4<Float>.zero
            for part in 0..<4 where down[part] > 0 && size[part] > limit[part] { length[part] = Float(size[part] / down[part]) }
            for at in 0..<count { x[at] += step[at] * length; left[at] -= moved[at] * length }
            let new = inner(left, left, scaled: true)
            var keep = SIMD4<Float>.zero
            for part in 0..<4 where size[part] > 0 { keep[part] = Float(new[part] / size[part]) }
            for at in 0..<count { step[at] = left[at] / own[at] + step[at] * keep }
            size = new
        }
        return x
    }
}
