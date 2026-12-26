import Foundation

/// Finds where a line crosses a model's surface, without looking at every triangle.
struct SurfaceGrid {
    private let mesh: Mesh
    let normals: [SIMD3<Float>]
    private let low: SIMD3<Float>
    private let cell: Float
    private let count: SIMD3<Int>
    private var cells: [[Int32]]

    init?(_ mesh: Mesh, cell: Float = 4) {
        guard let bounds = mesh.bounds, !mesh.triangles.isEmpty else { return nil }
        // Large models get larger cells, so the grid stays small.
        let cell = max(cell, bounds.size.max() / 120)
        self.mesh = mesh
        self.cell = cell
        low = bounds.low
        count = SIMD3<Int>(bounds.size / cell) &+ 1
        cells = Array(repeating: [], count: count.x * count.y * count.z)
        normals = mesh.triangles.map { t in
            let a = mesh.points[Int(t.x)]
            return unit(cross(mesh.points[Int(t.y)] - a, mesh.points[Int(t.z)] - a))
        }
        for (at, t) in mesh.triangles.enumerated() {
            let a = mesh.points[Int(t.x)], b = mesh.points[Int(t.y)], c = mesh.points[Int(t.z)]
            visit(pointwiseMin(a, pointwiseMin(b, c)), pointwiseMax(a, pointwiseMax(b, c))) { cells[$0].append(Int32(at)) }
        }
    }

    private func visit(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ use: (Int) -> Void) {
        let first = (from - low) / cell, last = (to - low) / cell
        var a = SIMD3<Int>.zero, b = SIMD3<Int>.zero
        for axis in 0..<3 {
            a[axis] = max(0, Int(first[axis].rounded(.down)))
            b[axis] = min(count[axis] - 1, Int(last[axis].rounded(.down)))
            guard a[axis] <= b[axis] else { return }
        }
        for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x { use((z * count.y + y) * count.x + x) } } }
    }

    /// How far along `way` the nearest crossing is, in front or behind. Only surface that faces a similar direction counts,
    /// so the other side of a thin part doesn't.
    func crossing(from point: SIMD3<Float>, along way: SIMD3<Float>, within reach: Float) -> Float? {
        var best: Float?
        let a = point - way * reach, b = point + way * reach
        visit(pointwiseMin(a, b), pointwiseMax(a, b)) { id in
            for at in cells[id] {
                let t = mesh.triangles[Int(at)]
                guard dot(normals[Int(at)], way) > 0.35 else { continue }
                let p = mesh.points[Int(t.x)], u = mesh.points[Int(t.y)] - p, v = mesh.points[Int(t.z)] - p
                let h = cross(way, v), det = dot(u, h)
                guard abs(det) > 1e-9 else { continue }
                let s = point - p, first = dot(s, h) / det
                guard first >= -1e-4, first <= 1.0001 else { continue }
                let q = cross(s, u), second = dot(way, q) / det
                guard second >= -1e-4, first + second <= 1.0001 else { continue }
                let distance = dot(v, q) / det
                if abs(distance) <= reach, abs(distance) < abs(best ?? .infinity) { best = distance }
            }
        }
        return best
    }
}

func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }
func unit(_ a: SIMD3<Float>) -> SIMD3<Float> {
    let length = dot(a, a).squareRoot()
    return length > 0 ? a / length : .zero
}

public extension Mesh {
    /// The direction the surface faces at each point.
    internal func pointNormals() -> [SIMD3<Float>] {
        var sums = [SIMD3<Float>](repeating: .zero, count: points.count)
        for t in triangles {
            let a = points[Int(t.x)], face = cross(points[Int(t.y)] - a, points[Int(t.z)] - a)
            sums[Int(t.x)] += face; sums[Int(t.y)] += face; sums[Int(t.z)] += face
        }
        return sums.map(unit)
    }

    /// Several models built from the same photos, joined into one. Each point of this model moves to the middle of where the builds
    /// put the surface there, so a dent that only some have disappears. `doubt` says for each point how much they disagree, in millimeters,
    /// which is where the model is most likely wrong.
    func blended(with others: [Mesh]) -> (mesh: Mesh, doubt: [Float]) {
        let normals = pointNormals()
        guard let own = SurfaceGrid(self) else { return (self, []) }
        let grids = others.compactMap { SurfaceGrid($0.aligned(to: own)) }
        var result = self, doubt = [Float](repeating: 0, count: points.count)
        for at in points.indices where normals[at] != .zero {
            var places: [Float] = [0]
            for grid in grids { if let place = grid.crossing(from: points[at], along: normals[at], within: 6) { places.append(place) } }
            guard places.count >= 4 else {
                // Most builds have no surface here at all.
                doubt[at] = grids.count >= 3 ? 6 : 0
                continue
            }
            let middle = Self.median(places)
            result.points[at] += normals[at] * middle
            doubt[at] = Self.median(places.map { abs($0 - middle) })
        }
        return (result, evened(evened(doubt)))
    }

    /// Averages a value with that of the neighboring points.
    private func evened(_ values: [Float]) -> [Float] {
        var sums = values, counts = [Float](repeating: 1, count: values.count)
        for t in triangles {
            let (a, b, c) = (Int(t.x), Int(t.y), Int(t.z))
            sums[a] += values[b] + values[c]; sums[b] += values[a] + values[c]; sums[c] += values[a] + values[b]
            counts[a] += 2; counts[b] += 2; counts[c] += 2
        }
        return zip(sums, counts).map { $0 / $1 }
    }

    private static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted(), half = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
    }

    /// Turned and moved to lie on another model of the same object, without resizing. They have to be close already.
    internal func aligned(to other: SurfaceGrid) -> Mesh {
        let every = max(1, points.count / 3000)
        var moved = self
        for round in 0..<20 {
            let normals = moved.pointNormals(), middle = moved.bounds?.center ?? .zero
            var pairs: [(place: SIMD3<Float>, normal: SIMD3<Float>, gap: Float)] = []
            for at in stride(from: 0, to: moved.points.count, by: every) where normals[at] != .zero {
                if let gap = other.crossing(from: moved.points[at], along: normals[at], within: round < 6 ? 15 : 6) { pairs.append((moved.points[at] - middle, normals[at], gap)) }
            }
            guard pairs.count >= 50 else { return self }
            // Parts that really differ shouldn't pull on the rest.
            let limit = max(0.05, Self.median(pairs.map { abs($0.gap) }) * 3)
            var left = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
            for pair in pairs where abs(pair.gap) <= limit {
                let turn = cross(pair.place, pair.normal)
                let row = [turn.x, turn.y, turn.z, pair.normal.x, pair.normal.y, pair.normal.z, pair.gap].map(Double.init)
                for a in 0..<6 { for b in 0..<7 { left[a][b] += row[a] * row[b] } }
            }
            for at in 0..<6 { left[at][at] *= 1.000001; left[at][at] += 1e-9 }
            guard let step = Self.solve(left) else { return moved }
            let spin = SIMD3<Float>(Float(step[0]), Float(step[1]), Float(step[2])), shift = SIMD3<Float>(Float(step[3]), Float(step[4]), Float(step[5]))
            let angle = dot(spin, spin).squareRoot(), axis = unit(spin)
            guard angle < 0.5 else { return moved }
            moved = moved.turned { point in
                let p = point - middle
                let turned = p * cos(angle) + cross(axis, p) * sin(angle) + axis * dot(axis, p) * (1 - cos(angle))
                return turned + middle + shift
            }
            if angle < 1e-5, dot(shift, shift) < 1e-6 { break }
        }
        return moved
    }

    /// Six equations, with the right side in the last column.
    private static func solve(_ start: [[Double]]) -> [Double]? {
        var rows = start
        let n = rows.count
        for column in 0..<n {
            let best = (column..<n).max { abs(rows[$0][column]) < abs(rows[$1][column]) }!
            guard abs(rows[best][column]) > 1e-12 else { return nil }
            rows.swapAt(column, best)
            for row in 0..<n where row != column {
                let share = rows[row][column] / rows[column][column]
                for at in column...n { rows[row][at] -= share * rows[column][at] }
            }
        }
        return (0..<n).map { rows[$0][n] / rows[$0][$0] }
    }
}

/// A blended scan on disk, with what the builds disagreed on.
public struct BlendedScan: Codable, Equatable, Sendable {
    private var points: Data, triangles: Data, colors: Data, doubts: Data
    public var builds: Int

    public init(mesh: Mesh, doubt: [Float], builds: Int) {
        var points: [UInt32] = [], triangles: [UInt32] = [], colors: [UInt8] = []
        for p in mesh.points { points += [p.x.bitPattern, p.y.bitPattern, p.z.bitPattern] }
        for t in mesh.triangles { triangles += [t.x, t.y, t.z] }
        for c in mesh.colors { colors += [c.x, c.y, c.z] }
        self.points = Self.bytes(points)
        self.triangles = Self.bytes(triangles)
        self.colors = Data(colors)
        doubts = Self.bytes(doubt.map(\.bitPattern))
        self.builds = builds
    }

    private static func bytes(_ numbers: [UInt32]) -> Data {
        var result: [UInt8] = []
        result.reserveCapacity(numbers.count * 4)
        for number in numbers { for shift: UInt32 in [0, 8, 16, 24] { result.append(UInt8(truncatingIfNeeded: number >> shift)) } }
        return Data(result)
    }

    private static func numbers(_ data: Data) -> [UInt32] {
        let bytes = [UInt8](data)
        var result: [UInt32] = []
        result.reserveCapacity(bytes.count / 4)
        for at in stride(from: 0, to: bytes.count - 3, by: 4) {
            var number: UInt32 = 0
            for part in (0..<4).reversed() { number = number << 8 | UInt32(bytes[at + part]) }
            result.append(number)
        }
        return result
    }

    public var doubt: [Float] { Self.numbers(doubts).map(Float.init(bitPattern:)) }
    public var mesh: Mesh {
        let p = Self.numbers(points).map(Float.init(bitPattern:)), t = Self.numbers(triangles), c = [UInt8](colors)
        var result = Mesh()
        for at in stride(from: 0, to: p.count - 2, by: 3) { result.points.append(SIMD3(p[at], p[at + 1], p[at + 2])) }
        for at in stride(from: 0, to: t.count - 2, by: 3) { result.triangles.append(SIMD3(t[at], t[at + 1], t[at + 2])) }
        for at in stride(from: 0, to: c.count - 2, by: 3) { result.colors.append(SIMD3(c[at], c[at + 1], c[at + 2])) }
        return result
    }
}
