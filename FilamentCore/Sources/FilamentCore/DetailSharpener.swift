import Foundation

/// A photo from a scan, turned upright, and where its camera was.
public struct ScanPhoto: Sendable {
    public let width: Int, height: Int
    /// Four bytes per pixel, row by row from the top.
    public let rgba: [UInt8]
    /// The camera's axes in the model's space: to the right of the picture, up in it, and backward, away from what it shows.
    public let right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>
    /// The camera's place, in the model's millimeters.
    public let place: SIMD3<Float>
    /// How far the lens zooms and where its middle is, in pixels.
    public let focal: Float, middle: SIMD2<Float>

    public init?(rgba: [UInt8], width: Int, height: Int, right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>, place: SIMD3<Float>, focal: Float, middle: SIMD2<Float>) {
        guard rgba.count >= width * height * 4, width >= DetailSharpener.tileWidth, height >= DetailSharpener.tileHeight, focal > 0 else { return nil }
        self.rgba = rgba; self.width = width; self.height = height
        self.right = right; self.up = up; self.back = back; self.place = place; self.focal = focal; self.middle = middle
    }
}

/// Raises the small details of a scan that its photos show but the model lost.
///
/// A picture model guesses how far away everything in a small piece of a photo is. Those guesses are wrong in the large and right in the small,
/// so only the fine slopes are used, averaged over many photos, and turned into small moves of the surface.
public struct DetailSharpener: Sendable {
    /// A piece of a photo, enlarged to the size the picture model takes.
    public struct Tile: Sendable {
        /// The left top corner in the photo.
        public let x: Int, y: Int
        /// `inputWidth` by `inputHeight` pixels, four bytes each.
        public let rgba: [UInt8]
    }

    public static let inputWidth = 1064, inputHeight = 616
    static let tileWidth = 532, tileHeight = 308

    /// The model with four times four times as many triangles, still in its old shape.
    public let mesh: Mesh
    private let surface: SurfaceMath
    /// Light and dark on the scan itself, without the broad shades.
    private let marks: [Float]
    private var slopes: [SIMD3<Float>], weights: [Float]
    /// Photos that were used.
    public private(set) var used = 0

    /// `mesh` needs its small triangles and the scan's colors already. See `Mesh.split`.
    public init?(_ mesh: Mesh) {
        guard !mesh.triangles.isEmpty, mesh.colors.count == mesh.points.count else { return nil }
        self.mesh = mesh
        surface = SurfaceMath(mesh)
        let shade = mesh.colors.map { log((Float($0.x) + Float($0.y) + Float($0.z)) / 3 + 8) }
        marks = zip(shade, surface.smooth(shade, 3)).map { max(-0.25, min(0.25, $0 - $1)) }
        slopes = [SIMD3<Float>](repeating: .zero, count: mesh.points.count)
        weights = [Float](repeating: 0, count: mesh.points.count)
    }

    /// Adds what one photo shows. `depth` runs the picture model: a number for each pixel of the tile, larger for nearer.
    public mutating func add(_ photo: ScanPhoto, depth: (Tile) throws -> [Float]) throws {
        let count = mesh.points.count
        var spots = [SIMD2<Float>](repeating: .zero, count: count), far = [Float](repeating: 0, count: count), facing = far
        for at in 0..<count {
            let away = photo.place - mesh.points[at], z = dot(away, photo.back)
            far[at] = z
            guard z > 1 else { continue }
            facing[at] = dot(away, surface.normals[at]) / dot(away, away).squareRoot()
            spots[at] = photo.middle + SIMD2(-dot(away, photo.right), dot(away, photo.up)) * (photo.focal / z)
        }
        var seen = visible(photo, spots, far, facing)
        let shown = seen.indices.filter { seen[$0] }
        guard shown.count > 1000 else { return }
        let size = Self.median(shown.map { far[$0] }) / photo.focal
        align(&spots, shown, photo, millimeters: size)

        // Directions of the surface as the picture model sees them, joined over the tiles.
        var found = [SIMD3<Float>](repeating: .zero, count: count)
        var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
        for at in shown { low = pointwiseMin(low, spots[at]); high = pointwiseMax(high, spots[at]) }
        for y in Self.cuts(low.y - 30, high.y + 30, Self.tileHeight, photo.height) {
            for x in Self.cuts(low.x - 30, high.x + 30, Self.tileWidth, photo.width) {
                let inside = shown.filter { let p = spots[$0]; return p.x > Float(x + 8) && p.y > Float(y + 8) && p.x < Float(x + Self.tileWidth - 8) && p.y < Float(y + Self.tileHeight - 8) }
                guard inside.count >= 300 else { continue }
                try Task.checkCancellation()
                let answer = try depth(Tile(x: x, y: y, rgba: Self.enlarged(photo, x, y)))
                guard answer.count == Self.inputWidth * Self.inputHeight else { continue }
                Self.directions(answer, x, y, photo, inside, spots, far, into: &found)
            }
        }
        for at in 0..<count {
            seen[at] = seen[at] && found[at] != .zero
            guard seen[at] else { continue }
            let n = unit(found[at])
            // From the picture's x right, y down and z forward to the model's space.
            found[at] = photo.right * n.x - photo.up * n.y - photo.back * n.z
        }

        // Only the fine part of the slopes counts, and less at the rim of what this photo shows.
        let rim = surface.smooth(seen.map { $0 ? 1 : 0 }, 2)
        var fine = [SIMD4<Float>](repeating: .zero, count: count)
        for at in 0..<count where seen[at] {
            let weight = min(1, max(0, (facing[at] - 0.35) / 0.4)) * min(1, max(0, (rim[at] - 0.75) / 0.2)), normal = surface.normals[at], along = dot(found[at], normal)
            let slope = (found[at] - normal * along) / max(along, 0.4)
            fine[at] = SIMD4(slope * weight, weight)
        }
        let broad = surface.smooth(fine, 5)
        for at in 0..<count where fine[at].w > 0 && broad[at].w > 0.35 {
            // Sloping toward a side means that side is lower.
            let slope = SIMD3(fine[at].x, fine[at].y, fine[at].z) - SIMD3(broad[at].x, broad[at].y, broad[at].z) / broad[at].w * fine[at].w
            slopes[at] -= slope
            weights[at] += fine[at].w
        }
        used += 1
    }

    /// The model with its details raised, and how far each point moved, in millimeters.
    public func sharpened(strength: Float = 1) -> (mesh: Mesh, moved: [Float]) {
        // What the scan already has of the fine relief is part of the whole relief.
        let normals = surface.normals, broad = surface.smooth(normals.map { SIMD4($0, 0) }, 5)
        let whole = slopes.indices.map { at -> SIMD3<Float> in
            guard weights[at] >= 0.7 else { return .zero }
            let own = normals[at] - SIMD3(broad[at].x, broad[at].y, broad[at].z)
            return slopes[at] / weights[at] - (own - normals[at] * dot(own, normals[at]))
        }
        let heights = surface.heights(whole, reach: 5)
        let moved = heights.indices.map { heights[$0] * strength * min(1, max(0, (weights[$0] - 0.7) / 1.3)) }
        var result = mesh
        for at in moved.indices { result.points[at] += normals[at] * moved[at] }
        return (result, moved)
    }

    /// Details are fractions of a millimeter. Good results had at most 1.5% of their points move over 1 mm, and none over 2.3 mm. A broken one had 83%.
    public static func isBelievable(_ moved: [Float]) -> Bool {
        moved.allSatisfy { $0.isFinite && abs($0) < 10 } && moved.filter { abs($0) > 1 }.count * 20 <= moved.count
    }

    // MARK: One photo

    /// Which points the photo shows: turned toward it, inside it, and not behind something else.
    private func visible(_ photo: ScanPhoto, _ spots: [SIMD2<Float>], _ far: [Float], _ facing: [Float]) -> [Bool] {
        let cell: Float = 6, columns = photo.width / 6 + 1, rows = photo.height / 6 + 1
        var front = [Float](repeating: .infinity, count: columns * rows)
        func at(_ p: SIMD2<Float>) -> Int? {
            guard p.x >= 0, p.y >= 0, p.x < Float(photo.width), p.y < Float(photo.height) else { return nil }
            return Int(p.y / cell) * columns + Int(p.x / cell)
        }
        for point in spots.indices where far[point] > 1 { if let place = at(spots[point]) { front[place] = min(front[place], far[point]) } }
        var nearest = front
        for y in 0..<rows { for x in 0..<columns {
            for v in max(0, y - 1)...min(rows - 1, y + 1) { for u in max(0, x - 1)...min(columns - 1, x + 1) { nearest[y * columns + x] = min(nearest[y * columns + x], front[v * columns + u]) } }
        } }
        return spots.indices.map { point in
            let p = spots[point]
            guard facing[point] > 0.35, p.x > 8, p.y > 8, p.x < Float(photo.width - 8), p.y < Float(photo.height - 8), let place = at(p) else { return false }
            return far[point] < nearest[place] + 2.5
        }
    }

    /// The saved camera places are a few pixels off, so the scan's own marks are laid over the photo's.
    private func align(_ spots: inout [SIMD2<Float>], _ shown: [Int], _ photo: ScanPhoto, millimeters: Float) {
        let picture = Marks(photo, spots: shown.map { spots[$0] }, millimeters: millimeters)
        let some = stride(from: 0, to: shown.count, by: max(1, shown.count / 20_000)).map { shown[$0] }, places = some.map { spots[$0] }
        let mean = some.reduce(Float(0)) { $0 + marks[$1] } / Float(some.count), wanted = some.map { marks[$0] - mean }
        let strength = wanted.reduce(Float(0)) { $0 + $1 * $1 }
        guard strength > 0 else { return }
        let center = places.reduce(.zero, +) / Float(places.count)
        /// Each spot moved by a shift plus a small turn, stretch and skew.
        typealias Move = (shift: SIMD2<Float>, x: SIMD2<Float>, y: SIMD2<Float>)
        func moved(_ p: SIMD2<Float>, _ m: Move) -> SIMD2<Float> { let d = (p - center) / 400; return p + m.shift + m.x * d.x + m.y * d.y }
        func alike(_ move: Move) -> Float {
            var sum: Float = 0, square: Float = 0, both: Float = 0
            for (at, place) in places.enumerated() { let v = max(-0.4, min(0.4, picture.value(moved(place, move)))); sum += v; square += v * v; both += v * wanted[at] }
            let spread = square - sum * sum / Float(places.count)
            return spread > 0 ? both / (spread * strength).squareRoot() : 0
        }
        var best: Move = (.zero, .zero, .zero), most = alike(best)
        for (reach, step) in [(24, 3), (2, 1)] {
            let from = best.shift
            for x in stride(from: -reach, through: reach, by: step) { for y in stride(from: -reach, through: reach, by: step) {
                let next: Move = (from + SIMD2(Float(x), Float(y)), .zero, .zero), score = alike(next)
                if score > most { most = score; best = next }
            } }
        }
        var move = best
        for _ in 0..<8 {
            var table = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6), both: Float = 0
            let values = places.map { picture.value(moved($0, move)) }
            for at in values.indices { both += values[at] * wanted[at] }
            let scale = both / strength
            for (at, place) in places.enumerated() {
                let p = moved(place, move), slope = SIMD2(picture.value(p + SIMD2(1, 0)) - picture.value(p - SIMD2(1, 0)), picture.value(p + SIMD2(0, 1)) - picture.value(p - SIMD2(0, 1))) / 2
                let d = (place - center) / 400, error = Double(max(-0.15, min(0.15, scale * wanted[at] - values[at])))
                let row = [slope.x, slope.x * d.x, slope.x * d.y, slope.y, slope.y * d.x, slope.y * d.y].map(Double.init)
                for i in 0..<6 { for j in 0..<6 { table[i][j] += row[i] * row[j] }; table[i][6] += row[i] * error }
            }
            let hold = (0..<6).reduce(0) { $0 + table[$1][$1] } / 6 * 1e-3
            guard hold > 0 else { break }
            for i in 0..<6 { table[i][i] += hold }
            guard let answer = Self.solved(table) else { break }
            move.shift += SIMD2(answer[0], answer[3]); move.x += SIMD2(answer[1], answer[4]); move.y += SIMD2(answer[2], answer[5])
            let score = alike(move)
            if score > most { most = score; best = move }
        }
        for at in spots.indices { spots[at] = moved(spots[at], best) }
    }

    private static func solved(_ rows: [[Double]]) -> [Float]? {
        var t = rows
        let n = t.count
        for i in 0..<n {
            let pivot = (i..<n).max { abs(t[$0][i]) < abs(t[$1][i]) }!
            guard abs(t[pivot][i]) > 1e-12 else { return nil }
            t.swapAt(i, pivot)
            for r in 0..<n where r != i { let f = t[r][i] / t[i][i]; for c in i...n { t[r][c] -= f * t[i][c] } }
        }
        return (0..<n).map { Float(t[$0][n] / t[$0][$0]) }
    }

    static func median(_ values: [Float]) -> Float { values.isEmpty ? 0 : values.sorted()[values.count / 2] }

    /// Where tiles start so that they cover a range and overlap by a fifth.
    private static func cuts(_ low: Float, _ high: Float, _ length: Int, _ limit: Int) -> [Int] {
        let span = high - low, long = Float(length), count = max(1, Int(((span - long * 0.2) / (long * 0.8)).rounded(.up)))
        return (0..<count).map { at in
            let start = span <= long ? (low + high - long) / 2 : count == 1 ? low : low + (span - long) * Float(at) / Float(count - 1)
            return min(max(0, Int(start)), limit - length)
        }
    }

    /// A tile at twice its size, with smooth steps between the pixels.
    private static func enlarged(_ photo: ScanPhoto, _ x: Int, _ y: Int) -> [UInt8] {
        // The cubic curve's values a quarter pixel beside a pixel.
        func curve(_ t: Float) -> Float { let a: Float = -0.75, t = abs(t); return t <= 1 ? ((a + 2) * t - (a + 3)) * t * t + 1 : t < 2 ? ((a * t - 5 * a) * t + 8 * a) * t - 4 * a : 0 }
        let kernels = [[-1.75, -0.75, 0.25, 1.25].map { curve(Float($0)) }, [-1.25, -0.25, 0.75, 1.75].map { curve(Float($0)) }]
        var result = [UInt8](repeating: 255, count: inputWidth * inputHeight * 4)
        result.withUnsafeMutableBufferPointer { buffer in
            let out = Shared(base: buffer.baseAddress!)
            photo.rgba.withUnsafeBufferPointer { input in
                let input = Shared(base: UnsafeMutablePointer(mutating: input.baseAddress!)), width = photo.width
                DispatchQueue.concurrentPerform(iterations: inputHeight) { row in
                    // The upper half of a pixel leans on the one above it.
                    let down = kernels[row % 2], top = row / 2 - (row % 2 == 0 ? 2 : 1)
                    var line = [SIMD3<Float>](repeating: .zero, count: tileWidth)
                    for part in 0..<4 {
                        let from = (y + min(tileHeight - 1, max(0, top + part))) * width + x
                        for column in 0..<tileWidth { let p = (from + column) * 4; line[column] += SIMD3(Float(input.base[p]), Float(input.base[p + 1]), Float(input.base[p + 2])) * down[part] }
                    }
                    for column in 0..<inputWidth {
                        let across = kernels[column % 2], left = column / 2 - (column % 2 == 0 ? 2 : 1)
                        var sum = SIMD3<Float>.zero
                        for part in 0..<4 { sum += line[min(tileWidth - 1, max(0, left + part))] * across[part] }
                        let at = (row * inputWidth + column) * 4
                        for c in 0..<3 { out.base[at + c] = UInt8(max(0, min(255, sum[c].rounded()))) }
                    }
                }
            }
        }
        return result
    }

    /// Fits the picture model's answer to the scan's distances, and adds the direction it gives at each point.
    private static func directions(_ raw: [Float], _ x: Int, _ y: Int, _ photo: ScanPhoto, _ inside: [Int], _ spots: [SIMD2<Float>], _ far: [Float], into found: inout [SIMD3<Float>]) {
        let width = inputWidth, height = inputHeight
        func value(_ p: SIMD2<Float>) -> Float {
            let u = Int(p.x), v = Int(p.y), a = p.x - Float(u), b = p.y - Float(v), at = v * width + u
            return (raw[at] * (1 - a) + raw[at + 1] * a) * (1 - b) + (raw[at + width] * (1 - a) + raw[at + width + 1] * a) * b
        }
        let places = inside.map { (spots[$0] - SIMD2(Float(x), Float(y))) * 2 - 0.5 }, guesses = places.map(value), wanted = inside.map { 1 / far[$0] }
        var keep = [Bool](repeating: true, count: inside.count), slope: Float = 0, base: Float = 0
        for _ in 0..<4 {
            var n = 0.0, sx = 0.0, sy = 0.0, xx = 0.0, xy = 0.0
            for at in keep.indices where keep[at] { let a = Double(guesses[at]), b = Double(wanted[at]); n += 1; sx += a; sy += b; xx += a * a; xy += a * b }
            let spread = xx - sx * sx / max(1, n)
            guard n > 2, spread > 0 else { break }
            slope = Float((xy - sx * sy / n) / spread)
            base = Float(sy / n) - slope * Float(sx / n)
            let errors = guesses.indices.map { abs(guesses[$0] * slope + base - wanted[$0]) }, limit = 3 * median(errors) + 1e-9
            keep = errors.map { $0 < limit }
        }
        if slope <= 0 { slope = 0; base = median(wanted) }
        let soft = blurred(raw, width, height, 2)
        func place(_ u: Int, _ v: Int) -> SIMD3<Float> {
            let z = 1 / max(soft[v * width + u] * slope + base, 0.0001)
            return SIMD3((Float(x) + (Float(u) + 0.5) / 2 - photo.middle.x) / photo.focal * z, (Float(y) + (Float(v) + 0.5) / 2 - photo.middle.y) / photo.focal * z, z)
        }
        func normal(_ u: Int, _ v: Int) -> SIMD3<Float> { -unit(cross(place(u + 1, v) - place(u - 1, v), place(u, v + 1) - place(u, v - 1))) }
        for (at, point) in inside.enumerated() {
            let p = places[at], u = Int(p.x), v = Int(p.y), a = p.x - Float(u), b = p.y - Float(v)
            let top = normal(u, v) * (1 - a) + normal(u + 1, v) * a, bottom = normal(u, v + 1) * (1 - a) + normal(u + 1, v + 1) * a
            let rim = min(p.x, Float(width) - p.x, p.y, Float(height) - p.y)
            found[point] += (top * (1 - b) + bottom * b) * (rim * rim.squareRoot())
        }
    }

    /// A Gaussian blur for small distances.
    static func blurred(_ values: [Float], _ width: Int, _ height: Int, _ reach: Float) -> [Float] {
        let radius = max(1, Int((reach * 3).rounded(.up))), raw = (-radius...radius).map { exp(-Float($0 * $0) / (2 * reach * reach)) }, whole = raw.reduce(0, +), kernel = raw.map { $0 / whole }
        func pass(_ input: [Float], _ step: Int, _ length: Int, _ lines: Int, _ next: Int) -> [Float] {
            var result = input
            result.withUnsafeMutableBufferPointer { buffer in
                let out = Shared(base: buffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: lines) { line in
                    input.withUnsafeBufferPointer { input in kernel.withUnsafeBufferPointer { kernel in
                        for at in 0..<length {
                            var sum: Float = 0
                            for k in -radius...radius { sum += input[line * next + min(length - 1, max(0, at + k)) * step] * kernel[k + radius] }
                            out.base[line * next + at * step] = sum
                        }
                    } }
                }
            }
            return result
        }
        return pass(pass(values, 1, width, height, width), width, height, width, 1)
    }
}

/// The marks in the part of a photo that shows the object, at half its size and without the broad shades.
private struct Marks {
    let left: Int, top: Int, width: Int, height: Int
    private let values: [Float]

    init(_ photo: ScanPhoto, spots: [SIMD2<Float>], millimeters: Float) {
        var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
        for p in spots { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        // Room for the search and for the widest blur.
        let room = 60 + 6 / millimeters
        let left = max(0, Int((low.x - room) / 2)), top = max(0, Int((low.y - room) / 2)), right = min(photo.width / 2, Int((high.x + room) / 2)), bottom = min(photo.height / 2, Int((high.y + room) / 2))
        let width = max(2, right - left), height = max(2, bottom - top)
        self.left = left; self.top = top; self.width = width; self.height = height
        var gray = [Float](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width {
            var sum = 0
            for v in 0..<2 { for u in 0..<2 { let at = (((top + y) * 2 + v) * photo.width + (left + x) * 2 + u) * 4; sum += Int(photo.rgba[at]) + Int(photo.rgba[at + 1]) + Int(photo.rgba[at + 2]) } }
            gray[y * width + x] = Float(sum) / 12
        } }
        // Halving the picture already blurs it a little.
        let logs = DetailSharpener.blurred(gray, width, height, max(0.4, 0.15 / millimeters / 2)).map { log($0 + 8) }
        let broad = Self.wide(logs, width, height, 3 / millimeters / 2)
        values = zip(logs, broad).map { $0 - $1 }
    }

    /// Three running averages come close to a Gaussian blur, however wide it is.
    private static func wide(_ values: [Float], _ width: Int, _ height: Int, _ reach: Float) -> [Float] {
        let radius = max(1, Int(((reach * reach * 4 + 1).squareRoot() / 2 - 0.5).rounded()))
        var result = values
        func pass(_ step: Int, _ length: Int, _ lines: Int, _ next: Int) {
            var line = [Float](repeating: 0, count: length)
            for at in 0..<lines {
                for i in 0..<length { line[i] = result[at * next + i * step] }
                var sum = (-radius...radius).reduce(Float(0)) { $0 + line[min(length - 1, max(0, $1))] }
                for i in 0..<length {
                    result[at * next + i * step] = sum / Float(radius * 2 + 1)
                    sum += line[min(length - 1, i + radius + 1)] - line[max(0, i - radius)]
                }
            }
        }
        for _ in 0..<3 { pass(1, width, height, width); pass(width, height, width, 1) }
        return result
    }

    /// At a place in the full photo.
    func value(_ p: SIMD2<Float>) -> Float {
        let x = min(Float(width) - 1.001, max(0, p.x / 2 - Float(left) - 0.5)), y = min(Float(height) - 1.001, max(0, p.y / 2 - Float(top) - 0.5))
        let u = Int(x), v = Int(y), a = x - Float(u), b = y - Float(v), at = v * width + u
        return (values[at] * (1 - a) + values[at + 1] * a) * (1 - b) + (values[at + width] * (1 - a) + values[at + width + 1] * a) * b
    }
}

public extension Mesh {
    /// Cuts every triangle into four, without changing the shape.
    func split() -> Mesh {
        var result = self, middles: [UInt64: UInt32] = [:]
        middles.reserveCapacity(triangles.count * 2)
        result.triangles = []
        result.triangles.reserveCapacity(triangles.count * 4)
        func middle(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let known = middles[key] { return known }
            let id = UInt32(result.points.count)
            middles[key] = id
            result.points.append((points[Int(a)] + points[Int(b)]) / 2)
            if !colors.isEmpty { result.colors.append(SIMD3<UInt8>(truncatingIfNeeded: (SIMD3<Int>(truncatingIfNeeded: colors[Int(a)]) &+ SIMD3<Int>(truncatingIfNeeded: colors[Int(b)])) / 2)) }
            return id
        }
        for t in triangles {
            let x = middle(t.x, t.y), y = middle(t.y, t.z), z = middle(t.z, t.x)
            result.triangles += [SIMD3(t.x, x, z), SIMD3(x, t.y, y), SIMD3(z, y, t.z), SIMD3(x, y, z)]
        }
        return result
    }
}
