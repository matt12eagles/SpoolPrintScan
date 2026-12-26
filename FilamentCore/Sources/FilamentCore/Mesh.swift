import Foundation

/// A triangle model in millimeters, with z pointing up.
public struct Mesh: Equatable, Sendable {
    public var points: [SIMD3<Float>]
    public var triangles: [SIMD3<UInt32>]

    /// The scanned red, green and blue at each point. Empty for a model without colors of its own.
    public var colors: [SIMD3<UInt8>]

    public init(points: [SIMD3<Float>] = [], triangles: [SIMD3<UInt32>] = [], colors: [SIMD3<UInt8>] = []) {
        self.points = points
        self.triangles = triangles
        self.colors = colors
    }

    public struct Bounds: Equatable, Sendable {
        public var low: SIMD3<Float>
        public var high: SIMD3<Float>
        public var size: SIMD3<Float> { high - low }
        public var center: SIMD3<Float> { (low + high) / 2 }
    }

    /// Nil for an empty model.
    public var bounds: Bounds? {
        guard var low = points.first else { return nil }
        var high = low
        for point in points { low = pointwiseMin(low, point); high = pointwiseMax(high, point) }
        return Bounds(low: low, high: high)
    }

    public func moved(by offset: SIMD3<Float>) -> Mesh { turned { $0 + offset } }
    public func scaled(by factor: Float) -> Mesh { turned { $0 * factor } }

    /// Applies a rotation. It must not mirror the model, which would turn it inside out.
    func turned(_ rotate: (SIMD3<Float>) -> SIMD3<Float>) -> Mesh { Mesh(points: points.map(rotate), triangles: triangles, colors: colors) }

    /// A quarter turn that brings the back of the model to the top.
    public func tippedForward() -> Mesh { turned { SIMD3($0.x, -$0.z, $0.y) } }
    /// A quarter turn on the print plate.
    public func spun() -> Mesh { turned { SIMD3(-$0.y, $0.x, $0.z) } }

    /// Centered on the print plate, resting on it.
    public func onPlate() -> Mesh {
        guard let bounds else { return self }
        return moved(by: -SIMD3(bounds.center.x, bounds.center.y, bounds.low.z))
    }

    public mutating func append(_ other: Mesh) {
        let start = UInt32(points.count)
        if !colors.isEmpty || !other.colors.isEmpty {
            func filled(_ mesh: Mesh) -> [SIMD3<UInt8>] { mesh.colors.isEmpty ? Array(repeating: SIMD3(repeating: 128), count: mesh.points.count) : mesh.colors }
            colors = filled(self) + filled(other)
        }
        points += other.points
        triangles += other.triangles.map { $0 &+ SIMD3(repeating: start) }
    }

    public var volume: Float {
        triangles.reduce(0) { sum, t in
            let a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
            return sum + (a.x * (b.y * c.z - b.z * c.y) + a.y * (b.z * c.x - b.x * c.z) + a.z * (b.x * c.y - b.y * c.x)) / 6
        }
    }

    /// Joins corners that sit in the same place, and drops triangles with no area. STL files repeat every corner.
    public func welded() -> Mesh {
        var index: [SIMD3<Float>: UInt32] = [:]
        index.reserveCapacity(points.count / 4)
        var result = Mesh()
        result.triangles.reserveCapacity(triangles.count)
        let ids = points.enumerated().map { at, point -> UInt32 in
            // Adding zero turns -0 into 0, so both land on the same corner.
            let key = ((point * 10_000).rounded(.toNearestOrAwayFromZero) / 10_000) + SIMD3<Float>(repeating: 0)
            if let id = index[key] { return id }
            let id = UInt32(result.points.count)
            index[key] = id
            result.points.append(point)
            if !colors.isEmpty { result.colors.append(colors[at]) }
            return id
        }
        for t in triangles {
            let n = SIMD3(ids[Int(t.x)], ids[Int(t.y)], ids[Int(t.z)])
            if n.x != n.y, n.y != n.z, n.z != n.x { result.triangles.append(n) }
        }
        return result
    }

    private struct Edge: Hashable { var from: UInt32, to: UInt32 }

    /// Edges that have a triangle on one side only.
    private func openEdges() -> [Edge] {
        var balance: [Edge: Int] = [:]
        balance.reserveCapacity(triangles.count * 2)
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                if a < b { balance[Edge(from: a, to: b), default: 0] += 1 } else { balance[Edge(from: b, to: a), default: 0] -= 1 }
            }
        }
        return balance.filter { $0.value != 0 }
            .flatMap { edge, count in Array(repeating: count > 0 ? edge : Edge(from: edge.to, to: edge.from), count: abs(count)) }
            .sorted { ($0.from, $0.to) < ($1.from, $1.to) }
    }

    /// True when the surface has no holes, which a printer needs to tell inside from outside.
    public var isClosed: Bool { !triangles.isEmpty && openEdges().isEmpty }

    /// Covers each hole. Scans often have one underneath, where the camera could not see.
    public func closingHoles() -> Mesh {
        var next: [UInt32: [UInt32]] = [:]
        let open = openEdges()
        // A patch runs along the hole in the opposite direction to the triangles around it.
        for edge in open { next[edge.to, default: []].append(edge.from) }
        var result = self
        for start in open.map(\.to) {
            while next[start]?.isEmpty == false {
                var loop = [start]
                while let step = next[loop.last!]?.popLast() {
                    if step == start { break }
                    loop.append(step)
                }
                guard loop.count > 2 else { continue }
                let middle = loop.reduce(SIMD3<Float>.zero) { $0 + points[Int($1)] } / Float(loop.count)
                let id = UInt32(result.points.count)
                result.points.append(middle)
                if !colors.isEmpty { result.colors.append(colors[Int(loop[0])]) }
                for at in loop.indices { result.triangles.append(SIMD3(loop[at], loop[(at + 1) % loop.count], id)) }
            }
        }
        return result
    }

    /// Drops loose crumbs: pieces far smaller than the largest one.
    public func withoutCrumbs() -> Mesh { keeping { $0 * 20 >= $1 } }
    /// The largest connected piece.
    func largestPart() -> Mesh { keeping { $0 == $1 } }

    /// Every connected piece as a model of its own.
    func separated() -> [Mesh] {
        let group = connections()
        var place: [Int: Int] = [:], found: [Mesh] = []
        var ids = [UInt32?](repeating: nil, count: points.count)
        for t in triangles {
            let name = group[Int(t.x)], at = place[name] ?? found.count
            if at == found.count { place[name] = at; found.append(Mesh()) }
            var moved = SIMD3<UInt32>()
            for corner in 0..<3 {
                let old = Int(t[corner])
                if ids[old] == nil {
                    ids[old] = UInt32(found[at].points.count)
                    found[at].points.append(points[old])
                    if !colors.isEmpty { found[at].colors.append(colors[old]) }
                }
                moved[corner] = ids[old]!
            }
            found[at].triangles.append(moved)
        }
        return found
    }

    /// Roughly how thick a closed model is: a thin skin gives its thickness, a ball two thirds of its radius.
    var thickness: Float {
        let area = triangles.reduce(Float(0)) { sum, t in
            let a = points[Int(t.y)] - points[Int(t.x)], b = points[Int(t.z)] - points[Int(t.x)]
            let x: Float = a.y * b.z - a.z * b.y
            let y: Float = a.z * b.x - a.x * b.z
            let z: Float = a.x * b.y - a.y * b.x
            return sum + (x * x + y * y + z * z).squareRoot() / 2
        }
        return area > 0 ? 2 * volume / area : 0
    }

    /// For each point, a number shared by every point connected to it.
    private func connections() -> [Int] {
        var parent = Array(points.indices)
        func root(_ start: Int) -> Int {
            var at = start
            while parent[at] != at { parent[at] = parent[parent[at]]; at = parent[at] }
            return at
        }
        for t in triangles {
            let a = root(Int(t.x))
            parent[root(Int(t.y))] = a
            parent[root(Int(t.z))] = root(a)
        }
        return points.indices.map(root)
    }

    /// Keeps the connected pieces whose number of triangles passes the test against the largest one.
    private func keeping(_ test: (Int, Int) -> Bool) -> Mesh {
        let group = connections()
        var sizes: [Int: Int] = [:]
        for t in triangles { sizes[group[Int(t.x)], default: 0] += 1 }
        guard let largest = sizes.values.max(), sizes.count > 1 else { return self }
        var ids = [UInt32?](repeating: nil, count: points.count)
        var result = Mesh()
        for t in triangles where test(sizes[group[Int(t.x)]]!, largest) {
            var moved = SIMD3<UInt32>()
            for corner in 0..<3 {
                let old = Int(t[corner])
                if ids[old] == nil {
                    ids[old] = UInt32(result.points.count)
                    result.points.append(points[old])
                    if !colors.isEmpty { result.colors.append(colors[old]) }
                }
                moved[corner] = ids[old]!
            }
            result.triangles.append(moved)
        }
        return result
    }

    /// Evens out a rough surface. Each round pulls points toward their neighbors and then pushes them back a little further,
    /// which removes bumps without shrinking the model (Taubin smoothing).
    public func smoothed(rounds: Int) -> Mesh {
        guard rounds > 0 else { return self }
        var result = self
        for round in 0..<rounds * 2 {
            var sums = [SIMD3<Float>](repeating: .zero, count: points.count), counts = [Float](repeating: 0, count: points.count)
            for t in triangles {
                let (a, b, c) = (Int(t.x), Int(t.y), Int(t.z))
                let (p, q, r) = (result.points[a], result.points[b], result.points[c])
                sums[a] += q + r; sums[b] += p + r; sums[c] += p + q
                counts[a] += 2; counts[b] += 2; counts[c] += 2
            }
            let pull: Float = round % 2 == 0 ? 0.5 : -0.53
            for at in points.indices where counts[at] > 0 { result.points[at] += (sums[at] / counts[at] - result.points[at]) * pull }
        }
        return result
    }

    public static func box(_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> Mesh {
        let points = (0..<8).map { SIMD3($0 & 1 == 0 ? low.x : high.x, $0 & 2 == 0 ? low.y : high.y, $0 & 4 == 0 ? low.z : high.z) }
        let faces: [SIMD4<UInt32>] = [.init(0, 2, 3, 1), .init(4, 5, 7, 6), .init(0, 1, 5, 4), .init(2, 6, 7, 3), .init(0, 4, 6, 2), .init(1, 3, 7, 5)]
        return Mesh(points: points, triangles: faces.flatMap { [SIMD3($0.x, $0.y, $0.z), SIMD3($0.x, $0.z, $0.w)] })
    }
}

public enum ModelFileError: Error, Equatable {
    case unreadable
    case empty
    case tooLarge
}

// MARK: - STL

public enum STL {
    public static func read(_ data: Data) throws -> Mesh {
        let bytes = [UInt8](data)
        if bytes.count >= 84 {
            let count = Int(bytes[80]) | Int(bytes[81]) << 8 | Int(bytes[82]) << 16 | Int(bytes[83]) << 24
            if bytes.count == 84 + count * 50 || (count > 0 && bytes.count > 84 + count * 50 && !data.starts(with: Data("solid".utf8))) { return try binary(bytes, count: count) }
        }
        return try text(data)
    }

    private static func binary(_ bytes: [UInt8], count: Int) throws -> Mesh {
        guard count > 0 else { throw ModelFileError.empty }
        func number(_ at: Int) -> Float {
            Float(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24)
        }
        var mesh = Mesh()
        mesh.points.reserveCapacity(count * 3)
        for triangle in 0..<count {
            for corner in 0..<3 {
                let at = 84 + triangle * 50 + 12 + corner * 12
                mesh.points.append(SIMD3(number(at), number(at + 4), number(at + 8)))
            }
            mesh.triangles.append(SIMD3(0, 1, 2) &+ SIMD3(repeating: UInt32(triangle * 3)))
        }
        return try checked(mesh)
    }

    private static func text(_ data: Data) throws -> Mesh {
        guard data.starts(with: Data("solid".utf8)), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw ModelFileError.unreadable }
        var mesh = Mesh()
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count == 4, words[0].lowercased() == "vertex" else { continue }
            guard let x = Float(words[1]), let y = Float(words[2]), let z = Float(words[3]) else { throw ModelFileError.unreadable }
            mesh.points.append(SIMD3(x, y, z))
        }
        mesh.triangles = (0..<UInt32(mesh.points.count / 3)).map { SIMD3($0 * 3, $0 * 3 + 1, $0 * 3 + 2) }
        return try checked(mesh)
    }

    private static func checked(_ mesh: Mesh) throws -> Mesh {
        guard mesh.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw ModelFileError.unreadable }
        let welded = mesh.welded()
        guard !welded.triangles.isEmpty else { throw ModelFileError.empty }
        return welded
    }

    public static func write(_ parts: [ModelPart]) -> Data {
        var data = Data(count: 80)
        func add<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        add(UInt32(parts.reduce(0) { $0 + $1.mesh.triangles.count }).littleEndian)
        for mesh in parts.map(\.mesh) {
            for t in mesh.triangles {
                let a = mesh.points[Int(t.x)], u = mesh.points[Int(t.y)] - a, v = mesh.points[Int(t.z)] - a
                var normal = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                let length = (normal * normal).sum().squareRoot()
                normal = length > 0 ? normal / length : .zero
                for point in [normal, a, a + u, a + v] { for axis in 0..<3 { add(point[axis].bitPattern.littleEndian) } }
                add(UInt16(0))
            }
        }
        return data
    }
}

/// One color of a print.
public struct ModelPart: Equatable, Sendable {
    public var name: String
    public var mesh: Mesh
    public var colorName: String
    public var hex: String
    /// Set when the part prints in several colors. `colorName` and `hex` are then the color of its largest area.
    public var paint: Paint?

    public init(name: String, mesh: Mesh, colorName: String, hex: String, paint: Paint? = nil) {
        self.name = name
        self.mesh = mesh
        self.colorName = colorName
        self.hex = hex
        self.paint = paint
    }

    /// Every color the part prints in.
    public var rolls: [Paint.Roll] { paint?.joined.rolls ?? [Paint.Roll(colorName: colorName, hex: hex)] }
}
