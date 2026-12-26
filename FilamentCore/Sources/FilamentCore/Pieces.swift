import Foundation

/// A painted model cut into solid pieces of one color each, to print apart and glue together.
public struct Pieces: Sendable {
    public struct Piece: Identifiable, Sendable {
        public var id: Int
        public var roll: Paint.Roll
        /// In its place in the whole model.
        public var mesh: Mesh
        /// The straight line the piece comes off along, with length 1. Zero for the piece the others are glued to.
        public var pull: SIMD3<Float>
        /// Millimeters it reaches into the model, or nil when it goes all the way through.
        public var depth: Float?
        /// The direction its glued side faces, as far as there is one.
        var glued: SIMD3<Float>
    }

    /// The largest piece first.
    public var pieces: [Piece]
    /// Patches too small to print and glue. They take the color around them.
    public var tooSmall: Int

    /// How deep a flat patch is set into the model.
    static let depth: Float = 3
    /// Room for glue between a piece and the rest.
    static let gap: Float = 0.12
    /// In square millimeters. Smaller pieces are hard to hold.
    static let smallest: Float = 45

    /// Takes several seconds for a large model. Nil when the model has one color, has holes that can't be closed, or the work is cancelled.
    public init?(_ part: ModelPart, detail: Int = 200, progress: ((Double) -> Void)? = nil) {
        guard let paint = part.paint?.joined, paint.rolls.count > 1, paint.areas.count == part.mesh.triangles.count else { return nil }
        var mesh = part.mesh, areas = paint.areas
        if !mesh.isClosed {
            mesh = mesh.closingHoles()
            guard mesh.isClosed else { return nil }
            areas += [UInt8](repeating: 0, count: mesh.triangles.count - areas.count)
        }
        guard let bounds = mesh.bounds else { return nil }
        let sorted = Patches(mesh, areas)
        tooSmall = sorted.dropped
        let patches = sorted.list
        guard patches.count > 1 else { return nil }

        // The model as numbers on a grid: how deep each point lies, and which patches of the surface are closest to it.
        let cell = max(0.4, bounds.size.max() / Float(detail))
        guard var grid = Grid(bounds, cell: cell) else { return nil }
        grid.findInside(mesh)
        progress?(0.05)
        guard let near = Nearest(grid, mesh, sorted.patch, only: nil, progress: { progress?(0.05 + $0 * 0.3) }) else { return nil }
        // Under a patch that is only set in, the model belongs to the closest piece that goes all the way through.
        let through = patches.map(\.goesThrough), throughs = through.filter { $0 }.count
        var deep: Nearest?
        if throughs > 1 {
            deep = Nearest(grid, mesh, sorted.patch, only: through, progress: { progress?(0.35 + $0 * 0.3) })
            if deep == nil { return nil }
        }
        let main = patches.indices.filter { through[$0] }.max { patches[$0].area < patches[$1].area }!

        /// How far a grid point is inside a patch's own part of the model, in millimeters. Negative outside it.
        func side(_ index: Int, _ at: Int) -> Float {
            let first = Int(near.first[at]), second = Int(near.second[at])
            guard first >= 0 else { return -cell }
            let one = near.firstDistance[at], two = second < 0 ? one + 40 : near.secondDistance[at]
            if !through[index] {
                if first == index { return min((two - one) / 2, Self.depth - one) }
                return second == index ? max((one - two) / 2, one - two) - 0.001 : -max(cell, (two - one) / 2)
            }
            // Where a patch is set in, only what lies under it belongs to a piece that goes through.
            var left = Float.infinity
            if !through[first] { left = max((one - two) / 2, one - Self.depth) } else if second >= 0, !through[second] { left = max((two - one) / 2, two - Self.depth) }
            guard let deep else { return left }
            var ahead = ((deep.second[at] < 0 ? deep.firstDistance[at] + 40 : deep.secondDistance[at]) - deep.firstDistance[at]) / 2
            if deep.second[at] >= 0, let cut = sorted.cuts[SIMD2(min(deep.first[at], deep.second[at]), max(deep.first[at], deep.second[at]))] {
                // A flat cut between two pieces is easy to print and glue.
                let place = grid.place(at % grid.size.x, at / grid.size.x % grid.size.y, at / (grid.size.x * grid.size.y))
                let away = place - cut.center, above = (away * cut.normal).sum()
                // Only near the cut. Farther off, the flat side could slice through another part of the model.
                if (away * away).sum() < cut.reach * cut.reach { ahead = deep.first[at] < deep.second[at] ? -above : above }
            }
            return min(left, Int(deep.first[at]) == index ? ahead : Int(deep.second[at]) == index ? -ahead - 0.001 : -max(cell, ahead))
        }
        let depth = near.first.indices.map { grid.inside[$0] ? near.firstDistance[$0] : -near.firstDistance[$0] }

        // Every piece except the largest has to come off in a straight line. Find the direction in which the least is in its way.
        // Takes the pieces off one by one, so a piece can hold another one in place.
        struct Part { var patch: Int; var side: Field; var pull: SIMD3<Float>; var loss: Float; var halvings = 2; var flat: [SIMD3<Float>] = [] }
        var left = patches.indices.filter { $0 != main }.map { index in
            Part(patch: index, side: Field(grid, around: through[index] && patches[index].area > 400 ? nil : patches[index].bounds) { side(index, $0) }, pull: patches[index].facing, loss: 1,
                 flat: sorted.cuts.filter { $0.key.x == Int32(index) || $0.key.y == Int32(index) }.map(\.value.normal))
        }
        let share = Double(max(1, left.count))
        var gone = [Bool](repeating: false, count: grid.count), rest = [Float](repeating: .infinity, count: grid.count), made: [Piece] = []
        func take(_ part: Part) {
            let field = part.side.cleared(grid, depth, gone, pull: part.pull, gap: Self.gap / 2).connected(grid, depth)
            let shape = grid.surface(field, depth).largestPart()
            guard shape.volume > 30 else { return }
            field.each(grid) { at, value in
                rest[at] = min(rest[at], -value - Self.gap)
                // With the thin gap around it, which would otherwise look like something in the way.
                if value > -Self.gap * 2 { gone[at] = true }
            }
            made.append(Piece(id: made.count + 1, roll: paint.rolls[patches[part.patch].area2roll], mesh: shape, pull: part.pull, depth: through[part.patch] ? nil : Self.depth, glued: shape.gluedDirection(grid, near)))
        }
        while !left.isEmpty {
            var waiting: [Part] = []
            for var part in left {
                if Task.isCancelled { return nil }
                (part.pull, part.loss) = part.side.bestPull(grid, depth, gone, first: part.pull, along: part.flat)
                if part.loss < 0.004 { take(part) } else { waiting.append(part) }
            }
            progress?(0.65 + 0.3 * (1 - Double(waiting.count) / share))
            guard waiting.count == left.count else { left = waiting; continue }
            // Everything catches on something. The easiest comes off anyway, and what catches stays with the largest piece.
            var easiest = waiting.remove(at: waiting.indices.min { waiting[$0].loss < waiting[$1].loss }!)
            if easiest.loss > 0.1, easiest.halvings > 0, let (one, two) = easiest.side.halved(grid, depth) {
                // A piece that wraps around something can come off in two halves.
                let halves = [one, two].map { half -> Part in
                    let best = half.bestPull(grid, depth, gone, first: easiest.pull, along: easiest.flat)
                    return Part(patch: easiest.patch, side: half, pull: best.pull, loss: best.loss, halvings: easiest.halvings - 1, flat: easiest.flat)
                }
                if halves.contains(where: { $0.loss < easiest.loss * 0.5 }) { left = waiting + halves; continue }
                easiest.halvings = 0
            }
            take(easiest)
            left = waiting
        }
        guard !made.isEmpty else { return nil }
        // The cuts can separate a part of the body, such as a fingertip. It becomes a piece too, so nothing gets lost.
        // Only the skins left in the glue gaps, a fraction of a millimeter thick, are dropped.
        let bodies = grid.surface(Field(grid, around: nil) { min(40, rest[$0]) }, depth).separated().filter { $0.volume > 40 && $0.thickness > 0.8 }.sorted { $0.volume > $1.volume }
        guard let body = bodies.first, let center = body.bounds?.center else { return nil }
        let bodyRoll = paint.rolls[patches[main].area2roll]
        made.append(Piece(id: 0, roll: bodyRoll, mesh: body, pull: .zero, depth: nil, glued: .zero))
        for loose in bodies.dropFirst() {
            let away = loose.bounds!.center - center, length = (away * away).sum().squareRoot()
            made.append(Piece(id: made.count, roll: bodyRoll, mesh: loose, pull: length > 0 ? away / length : SIMD3(0, 0, 1), depth: nil, glued: loose.gluedDirection(grid, near)))
        }
        pieces = made.sorted { ($0.pull == .zero ? 1 : 0, $0.mesh.volume, $1.id) > ($1.pull == .zero ? 1 : 0, $1.mesh.volume, $0.id) }
    }

    // MARK: Printing

    /// Everything to print in one color.
    public struct Plate: Identifiable, Sendable {
        public var roll: Paint.Roll
        /// Side by side on the plate, glued side down where there is one.
        public var mesh: Mesh
        public var count: Int
        /// Wider than the plate of most Bambu Lab printers.
        public var isTooLarge: Bool
        public var id: String { roll.hex + roll.colorName }
    }

    public func plates(width: Float = 250) -> [Plate] {
        var rolls: [Paint.Roll] = []
        for piece in pieces where !rolls.contains(piece.roll) { rolls.append(piece.roll) }
        return rolls.map { roll in
            let laid = pieces.filter { $0.roll == roll }.map { $0.laidDown.onPlate() }.sorted { $0.bounds!.size.y > $1.bounds!.size.y }
            var plate = Mesh(), x: Float = 0, y: Float = 0, row: Float = 0
            for mesh in laid {
                let size = mesh.bounds!.size
                if x > 0, x + size.x > width { x = 0; y += row + 4; row = 0 }
                plate.append(mesh.moved(by: SIMD3(x + size.x / 2, y + size.y / 2, 0)))
                x += size.x + 4
                row = max(row, size.y)
            }
            let size = plate.bounds!.size
            return Plate(roll: roll, mesh: plate.onPlate(), count: laid.count, isTooLarge: max(size.x, size.y, size.z) > 256)
        }
    }
}

extension Pieces.Piece {
    /// Turned so the glued side faces the plate. A piece without one clear glued side stays upright.
    var laidDown: Mesh {
        let length = (glued * glued).sum().squareRoot()
        guard pull != .zero, length > 0.5 else { return mesh }
        let from = glued / length, to = SIMD3<Float>(0, 0, -1), along = (from * to).sum()
        if along > 0.9999 { return mesh }
        if along < -0.9999 { return mesh.turned { SIMD3($0.x, -$0.y, -$0.z) } }
        func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        let axis = cross(from, to)
        return mesh.turned { point in
            let once = cross(axis, point), twice = cross(axis, once)
            return point + once + twice / (1 + along)
        }
    }
}

/// The connected patches of one color on a model's surface.
private struct Patches {
    struct Patch {
        var area2roll: Int
        var area: Float
        var facing: SIMD3<Float>
        var middle: SIMD3<Float>
        var bounds: Mesh.Bounds
        /// The patch wraps around the model, like a sleeve or a tip, so the piece takes the whole thickness.
        var goesThrough: Bool
    }

    var list: [Patch] = []
    /// One entry per triangle: an index into `list`.
    var patch: [Int32]
    var dropped = 0
    /// Where two pieces that go all the way through meet along a nearly flat line. The normal points to the patch with the higher number.
    var cuts: [SIMD2<Int32>: (center: SIMD3<Float>, normal: SIMD3<Float>, reach: Float)] = [:]

    init(_ mesh: Mesh, _ areas: [UInt8]) {
        // The triangles across each edge.
        var across = [Int32](repeating: -1, count: mesh.triangles.count * 3)
        var open: [UInt64: Int32] = [:]
        open.reserveCapacity(mesh.triangles.count * 2)
        for (face, t) in mesh.triangles.enumerated() {
            for corner in 0..<3 {
                let a = t[corner], b = t[(corner + 1) % 3], key = UInt64(min(a, b)) << 32 | UInt64(max(a, b)), place = Int32(face * 3 + corner)
                if let other = open.removeValue(forKey: key) { across[Int(place)] = other / 3; across[Int(other)] = place / 3 } else { open[key] = place }
            }
        }
        var areas = areas
        patch = []
        while true {
            patch = [Int32](repeating: -1, count: areas.count)
            list = []
            var small: [(faces: [Int], next: UInt8)] = []
            for start in areas.indices where patch[start] < 0 {
                var faces = [start], at = 0, total: Float = 0, sum = SIMD3<Float>.zero, middle = SIMD3<Float>.zero, border: [UInt8: Int] = [:]
                var low = mesh.points[Int(mesh.triangles[start].x)], high = low
                patch[start] = Int32(list.count)
                while at < faces.count {
                    let face = faces[at], t = mesh.triangles[face]
                    at += 1
                    let a = mesh.points[Int(t.x)], u = mesh.points[Int(t.y)] - a, v = mesh.points[Int(t.z)] - a
                    let normal = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x) / 2
                    sum += normal
                    let size = (normal * normal).sum().squareRoot()
                    total += size
                    middle += (a + (u + v) / 3) * size
                    for corner in 0..<3 {
                        low = pointwiseMin(low, mesh.points[Int(t[corner])]); high = pointwiseMax(high, mesh.points[Int(t[corner])])
                        let other = Int(across[face * 3 + corner])
                        guard other >= 0 else { continue }
                        if areas[other] != areas[start] { border[areas[other], default: 0] += 1 }
                        else if patch[other] < 0 { patch[other] = Int32(list.count); faces.append(other) }
                    }
                }
                let length = (sum * sum).sum().squareRoot()
                if total < Pieces.smallest, let next = border.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key { small.append((faces, next)) }
                list.append(Patch(area2roll: Int(areas[start]), area: total, facing: length > 0 ? sum / length : SIMD3(0, 0, 1), middle: total > 0 ? middle / total : low, bounds: Mesh.Bounds(low: low, high: high), goesThrough: length < total * 0.45))
            }
            // The smallest first, because a dropped patch can join two others.
            guard let least = small.min(by: { $0.faces.count < $1.faces.count }), list.count > 1 else { break }
            for face in least.faces { areas[face] = least.next }
            dropped += 1
        }
        // Something has to hold the rest together.
        if let largest = list.indices.max(by: { list[$0].area < list[$1].area }) { list[largest].goesThrough = true }

        var borders: [SIMD2<Int32>: [SIMD3<Float>]] = [:]
        for (face, t) in mesh.triangles.enumerated() {
            for corner in 0..<3 {
                let other = Int(across[face * 3 + corner])
                guard other >= 0, patch[face] < patch[other], list[Int(patch[face])].goesThrough, list[Int(patch[other])].goesThrough else { continue }
                borders[SIMD2(patch[face], patch[other]), default: []].append((mesh.points[Int(t[corner])] + mesh.points[Int(t[(corner + 1) % 3])]) / 2)
            }
        }
        for (pair, line) in borders where line.count > 5 {
            let center = line.reduce(.zero, +) / Float(line.count)
            /// The spread of the border along a direction, as a square.
            func spread(_ way: SIMD3<Float>) -> Float { line.reduce(0) { let along = (($1 - center) * way).sum(); return $0 + along * along } / Float(line.count) }
            let whole = spread(SIMD3(1, 0, 0)) + spread(SIMD3(0, 1, 0)) + spread(SIMD3(0, 0, 1))
            // Turns toward the direction with the least spread, starting from three sides.
            var best = (way: SIMD3<Float>(0, 0, 1), spread: Float.infinity)
            for start in [SIMD3<Float>(1, 0.1, 0.2), SIMD3(0.2, 1, 0.1), SIMD3(0.1, 0.2, 1)] {
                var way = start
                for _ in 0..<40 {
                    let pulled = line.reduce(SIMD3<Float>.zero) { $0 + ($1 - center) * (($1 - center) * way).sum() } / Float(line.count)
                    way = way * whole - pulled
                    way /= (way * way).sum().squareRoot()
                }
                if spread(way) < best.spread { best = (way, spread(way)) }
            }
            // A line that only runs along one side has no clear plane.
            guard best.spread < whole * 0.02 else { continue }
            let low = list[Int(pair.x)].middle, high = list[Int(pair.y)].middle
            cuts[pair] = (center, ((high - low) * best.way).sum() < 0 ? -best.way : best.way, whole.squareRoot() * 1.6 + 2)
        }
    }
}

/// Evenly spaced points around a model.
private struct Grid {
    var origin: SIMD3<Float>
    var cell: Float
    var size: SIMD3<Int>
    var inside: [Bool]
    var count: Int { size.x * size.y * size.z }

    init?(_ bounds: Mesh.Bounds, cell: Float) {
        self.cell = cell
        // Off the model's own coordinates, so no grid point sits exactly on a flat side.
        origin = bounds.low - SIMD3(2.137, 2.291, 2.413) * cell
        let steps = (bounds.size / cell).rounded(.up)
        size = SIMD3(Int(steps.x) + 6, Int(steps.y) + 6, Int(steps.z) + 6)
        guard size.x > 0, size.y > 0, size.z > 0, size.x * size.y * size.z < 40_000_000 else { return nil }
        inside = [Bool](repeating: false, count: size.x * size.y * size.z)
    }

    func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * size.y + y) * size.x + x }
    func place(_ x: Int, _ y: Int, _ z: Int) -> SIMD3<Float> { origin + SIMD3(Float(x), Float(y), Float(z)) * cell }

    /// Follows lines from left to right and counts how often each crosses the surface.
    mutating func findInside(_ mesh: Mesh) {
        var crossings = [[Float]](repeating: [], count: size.y * size.z)
        for t in mesh.triangles {
            let a = mesh.points[Int(t.x)] - origin, b = mesh.points[Int(t.y)] - origin, c = mesh.points[Int(t.z)] - origin
            let ay = Double(a.y), az = Double(a.z), by = Double(b.y), bz = Double(b.z), cy = Double(c.y), cz = Double(c.z)
            let area = (by - ay) * (cz - az) - (cy - ay) * (bz - az)
            guard area != 0 else { continue }
            let step = Double(cell)
            let firstY = max(0, Int((min(ay, by, cy) / step).rounded(.up))), lastY = min(size.y - 1, Int((max(ay, by, cy) / step).rounded(.down)))
            let firstZ = max(0, Int((min(az, bz, cz) / step).rounded(.up))), lastZ = min(size.z - 1, Int((max(az, bz, cz) / step).rounded(.down)))
            guard firstY <= lastY, firstZ <= lastZ else { continue }
            for z in firstZ...lastZ {
                for y in firstY...lastY {
                    let py = Double(y) * step, pz = Double(z) * step
                    let v = ((py - ay) * (cz - az) - (cy - ay) * (pz - az)) / area
                    let w = ((by - ay) * (pz - az) - (py - ay) * (bz - az)) / area
                    guard v >= 0, w >= 0, v + w <= 1 else { continue }
                    crossings[z * size.y + y].append(Float(Double(a.x) + v * Double(b.x - a.x) + w * Double(c.x - a.x)))
                }
            }
        }
        for z in 0..<size.z {
            for y in 0..<size.y {
                let line = crossings[z * size.y + y].sorted()
                var next = 0, within = false
                for x in 0..<size.x {
                    while next < line.count, line[next] < Float(x) * cell { within.toggle(); next += 1 }
                    inside[index(x, y, z)] = within
                }
            }
        }
    }

    /// The value between grid points.
    func sample(_ values: [Float], _ place: SIMD3<Float>) -> Float {
        let spot = (place - origin) / cell, low = spot.rounded(.down), part = spot - low
        let x = Int(low.x), y = Int(low.y), z = Int(low.z)
        guard x >= 0, y >= 0, z >= 0, x < size.x - 1, y < size.y - 1, z < size.z - 1 else { return -.infinity }
        let at = index(x, y, z), row = size.x, layer = size.x * size.y
        func line(_ at: Int) -> Float { values[at] * (1 - part.x) + values[at + 1] * part.x }
        return (line(at) * (1 - part.y) + line(at + row) * part.y) * (1 - part.z) + (line(at + layer) * (1 - part.y) + line(at + layer + row) * part.y) * part.z
    }

    /// The solid where both `side` and `depth` are positive. Each cell is cut into six tetrahedra, and both cuts are straight inside one,
    /// so the result has no holes and keeps a sharp edge where the two meet.
    func surface(_ side: Field, _ depth: [Float]) -> Mesh {
        let low = side.low, box = side.box
        // Never exactly on the surface, which would leave triangles without size.
        let least = cell * 0.004
        func clear(_ number: Float) -> Float { abs(number) < least ? (number < 0 ? -least : least) : number }
        var one = [Float](repeating: -1, count: side.value.count), two = one
        for z in 0..<box.z {
            for y in 0..<box.y {
                for x in 0..<box.x {
                    let at = (z * box.y + y) * box.x + x
                    let isEdge = x == 0 || y == 0 || z == 0 || x == box.x - 1 || y == box.y - 1 || z == box.z - 1
                    two[at] = clear(depth[index(x + low.x, y + low.y, z + low.z)])
                    one[at] = isEdge ? -cell : clear(side.value[at])
                }
            }
        }

        var result = Mesh(), ids: [Key: UInt32] = [:]
        // The eight corners of a cell, and six ways to walk from the first to the last.
        let offsets = (0..<8).map { (($0 >> 2 & 1) * box.y + ($0 >> 1 & 1)) * box.x + ($0 & 1) }
        let walks: [(Int, Int, isEven: Bool)] = [(1, 3, true), (2, 6, true), (4, 5, true), (1, 5, false), (2, 3, false), (4, 6, false)]
        func place(_ at: Int) -> SIMD3<Double> {
            let point = self.place(at % box.x + low.x, at / box.x % box.y + low.y, at / (box.x * box.y) + low.z)
            return SIMD3(Double(point.x), Double(point.y), Double(point.z))
        }
        /// A corner of the result: on the edge between two grid points, or on the side of a tetrahedron where both cuts meet.
        struct Corner { var id: UInt32; var a: Int; var b: Int; var other: Double }

        one.withUnsafeBufferPointer { one in
            two.withUnsafeBufferPointer { two in
                func edge(_ a: Int, _ b: Int, _ cut: UnsafeBufferPointer<Float>, _ other: UnsafeBufferPointer<Float>, _ kind: Int) -> Corner {
                    let first = min(a, b), second = max(a, b)
                    let share = Double(cut[first]) / (Double(cut[first]) - Double(cut[second]))
                    let key = Key(a: first, b: second, c: -kind)
                    let value = Double(other[first]) * (1 - share) + Double(other[second]) * share
                    if let id = ids[key] { return Corner(id: id, a: first, b: second, other: value) }
                    let id = UInt32(result.points.count)
                    ids[key] = id
                    result.points.append(SIMD3<Float>(place(first) * (1 - share) + place(second) * share))
                    return Corner(id: id, a: first, b: second, other: value)
                }
                /// Cuts off the part of a flat face where the other field is negative.
                func trimmed(_ face: [Corner]) -> [UInt32] {
                    var kept: [UInt32] = []
                    for at in face.indices {
                        let now = face[at], next = face[(at + 1) % face.count]
                        if now.other > 0 { kept.append(now.id) }
                        guard (now.other > 0) != (next.other > 0) else { continue }
                        // The two edges share a corner, so together they name one side of the tetrahedron.
                        let three = Set([now.a, now.b, next.a, next.b]).sorted()
                        let key = Key(a: three[0], b: three[1], c: three[2])
                        if let id = ids[key] { kept.append(id); continue }
                        let share = now.other / (now.other - next.other)
                        let id = UInt32(result.points.count)
                        ids[key] = id
                        result.points.append(result.points[Int(now.id)] * Float(1 - share) + result.points[Int(next.id)] * Float(share))
                        kept.append(id)
                    }
                    return kept
                }
                func faces(_ at: [Int], isEven: Bool, _ cut: UnsafeBufferPointer<Float>, _ other: UnsafeBufferPointer<Float>, _ kind: Int) {
                    let within = at.map { cut[$0] > 0 }, number = within.filter { $0 }.count
                    guard number > 0, number < 4, at.contains(where: { other[$0] > 0 }) else { return }
                    var face: [Corner], flipped = !isEven
                    if number == 2 {
                        let (a, b, c, d): (Int, Int, Int, Int) = switch (within[0], within[1], within[2]) {
                        case (true, true, _): (0, 1, 2, 3)
                        case (true, _, true): (0, 2, 3, 1)
                        case (true, _, _): (0, 3, 1, 2)
                        case (_, true, true): (1, 2, 0, 3)
                        case (_, true, _): (1, 3, 2, 0)
                        default: (2, 3, 0, 1)
                        }
                        face = [(a, c), (a, d), (b, d), (b, c)].map { edge(at[$0.0], at[$0.1], cut, other, kind) }
                    } else {
                        let odd = within.firstIndex(of: number == 1)!
                        let ends = [[1, 2, 3], [0, 3, 2], [0, 1, 3], [0, 2, 1]][odd]
                        face = ends.map { edge(at[odd], at[$0], cut, other, kind) }
                        if number == 3 { flipped.toggle() }
                    }
                    let kept = trimmed(face)
                    guard kept.count > 2 else { return }
                    for next in 1..<kept.count - 1 {
                        result.triangles.append(flipped ? SIMD3(kept[0], kept[next + 1], kept[next]) : SIMD3(kept[0], kept[next], kept[next + 1]))
                    }
                }
                for z in 0..<box.z - 1 {
                    for y in 0..<box.y - 1 {
                        for x in 0..<box.x - 1 {
                            let base = (z * box.y + y) * box.x + x
                            var first = 0, second = 0
                            for corner in 0..<8 {
                                if one[base + offsets[corner]] > 0 { first |= 1 << corner }
                                if two[base + offsets[corner]] > 0 { second |= 1 << corner }
                            }
                            if first == 0 || second == 0 || first == 255 && second == 255 { continue }
                            for walk in walks {
                                let at = [base, base + offsets[walk.0], base + offsets[walk.1], base + offsets[7]]
                                faces(at, isEven: walk.isEven, one, two, 1)
                                faces(at, isEven: walk.isEven, two, one, 2)
                            }
                        }
                    }
                }
            }
        }
        // Drops the corners that were cut off again.
        var kept = [UInt32?](repeating: nil, count: result.points.count), points: [SIMD3<Float>] = []
        for face in result.triangles.indices {
            for corner in 0..<3 {
                let old = Int(result.triangles[face][corner])
                if kept[old] == nil { kept[old] = UInt32(points.count); points.append(result.points[old]) }
                result.triangles[face][corner] = kept[old]!
            }
        }
        result.points = points
        return result
    }

    private struct Key: Hashable { var a: Int, b: Int, c: Int }
}

/// Numbers for the part of a grid around one piece: how far each point is inside the piece's own share of the model.
private struct Field {
    var low: SIMD3<Int>, box: SIMD3<Int>
    var value: [Float]

    init(_ grid: Grid, around bounds: Mesh.Bounds?, _ number: (Int) -> Float) {
        low = .zero
        var high = grid.size &- 1
        if let bounds {
            let reach = Pieces.depth + grid.cell * 4
            let from = ((bounds.low - reach - grid.origin) / grid.cell).rounded(.down), to = ((bounds.high + reach - grid.origin) / grid.cell).rounded(.up)
            for axis in 0..<3 { low[axis] = max(0, Int(from[axis])); high[axis] = min(grid.size[axis] - 1, Int(to[axis])) }
        }
        box = high &- low &+ 1
        value = []
        value.reserveCapacity(box.x * box.y * box.z)
        for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x { value.append(number(grid.index(x, y, z))) } } }
    }

    func each(_ grid: Grid, _ use: (Int, Float) -> Void) {
        var at = 0
        for z in 0..<box.z { for y in 0..<box.y { for x in 0..<box.x { use(grid.index(x + low.x, y + low.y, z + low.z), value[at]); at += 1 } } }
    }

    private func local(_ x: Int, _ y: Int, _ z: Int) -> Int? {
        let x = x - low.x, y = y - low.y, z = z - low.z
        guard x >= 0, y >= 0, z >= 0, x < box.x, y < box.y, z < box.z else { return nil }
        return (z * box.y + y) * box.x + x
    }

    /// Points in the piece, spread evenly. With `skin`, only those just under the model's surface.
    private func points(_ grid: Grid, _ depth: [Float], skin: Bool, most: Int) -> [SIMD3<Float>] {
        var found: [SIMD3<Float>] = [], at = 0
        for z in 0..<box.z {
            for y in 0..<box.y {
                for x in 0..<box.x {
                    let deep = depth[grid.index(x + low.x, y + low.y, z + low.z)]
                    if value[at] > 0, deep > 0, !skin || deep < grid.cell * 1.2 { found.append(grid.place(x + low.x, y + low.y, z + low.z)) }
                    at += 1
                }
            }
        }
        let step = max(1, found.count / most)
        return stride(from: 0, to: found.count, by: step).map { found[$0] }
    }

    /// The direction to pull the piece off in, and which share of it the rest of the model would hold back.
    /// A piece with flat cuts slides best exactly along one of them, or straight away from it.
    func bestPull(_ grid: Grid, _ depth: [Float], _ gone: [Bool], first: SIMD3<Float>, along flat: [SIMD3<Float>] = []) -> (pull: SIMD3<Float>, loss: Float) {
        let points = points(grid, depth, skin: true, most: 250) + points(grid, depth, skin: false, most: 200)
        guard !points.isEmpty else { return (first, 1) }
        let far = Int((grid.size.max())) * 2, slack = grid.cell * 0.4
        func loss(_ way: SIMD3<Float>) -> Float {
            var held = 0
            for point in points {
                var spot = (point - grid.origin) / grid.cell + 0.5
                for _ in 0..<far {
                    spot += way
                    let x = Int(spot.x), y = Int(spot.y), z = Int(spot.z)
                    guard spot.x >= 0, spot.y >= 0, spot.z >= 0, x < grid.size.x, y < grid.size.y, z < grid.size.z else { break }
                    let at = grid.index(x, y, z)
                    guard depth[at] > slack, !gone[at] else { continue }
                    if let own = local(x, y, z), value[own] > -slack { continue }
                    held += 1
                    break
                }
            }
            return Float(held) / Float(points.count)
        }
        // Evenly spread directions, then closer ones around the best.
        let turn = Float.pi * (3 - Float(5).squareRoot()), count = 160
        var ways: [SIMD3<Float>] = []
        for normal in flat {
            ways += [normal, -normal]
            let other: SIMD3<Float> = abs(normal.x) < 0.6 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
            var side = other - normal * (other * normal).sum()
            side /= (side * side).sum().squareRoot()
            let upX: Float = normal.y * side.z - normal.z * side.y
            let upY: Float = normal.z * side.x - normal.x * side.z
            let upZ: Float = normal.x * side.y - normal.y * side.x
            let up = SIMD3<Float>(upX, upY, upZ)
            for index in 0..<16 {
                let turned: Float = Float(index) * .pi / 8
                let one: SIMD3<Float> = side * cos(turned), two: SIMD3<Float> = up * sin(turned)
                ways.append(one + two)
            }
        }
        ways.append(first)
        var best = (pull: ways[0], loss: loss(ways[0]))
        for way in ways.dropFirst() where best.loss > 0 {
            let now = loss(way)
            if now < best.loss { best = (way, now) }
        }
        for index in 0..<count where best.loss > 0 {
            let z = 1 - (Float(index) + 0.5) * 2 / Float(count), radius = (1 - z * z).squareRoot()
            let way = SIMD3(radius * cos(turn * Float(index)), radius * sin(turn * Float(index)), z), now = loss(way)
            if now < best.loss { best = (way, now) }
        }
        for reach in [Float(0.15), 0.07] where best.loss > 0 {
            let center = best.pull
            for index in 0..<26 {
                let code = index < 13 ? index : index + 1
                let raw = center + SIMD3(Float(code % 3 - 1), Float(code / 3 % 3 - 1), Float(code / 9 - 1)) * reach
                let way = raw / (raw * raw).sum().squareRoot(), now = loss(way)
                if now < best.loss { best = (way, now) }
            }
        }
        return best
    }

    /// The piece without what would catch on the rest of the model on its way out. All that is left can come off in a straight line.
    func cleared(_ grid: Grid, _ depth: [Float], _ gone: [Bool], pull: SIMD3<Float>, gap: Float) -> Field {
        // How far each grid point is inside what stays behind.
        var stays = depth
        for at in stays.indices where gone[at] { stays[at] = -grid.cell }
        each(grid) { at, own in stays[at] = min(stays[at], -own) }
        var result = self
        let far = grid.size.max() * 4, step = pull * grid.cell / 2
        var at = 0
        for z in 0..<box.z {
            for y in 0..<box.y {
                for x in 0..<box.x {
                    defer { at += 1 }
                    let index = grid.index(x + low.x, y + low.y, z + low.z)
                    guard value[at] > -grid.cell * 2, depth[index] > -grid.cell * 2 else { result.value[at] -= gap; continue }
                    var spot = grid.place(x + low.x, y + low.y, z + low.z), most = -Float.infinity
                    for _ in 0..<far {
                        spot += step
                        let now = grid.sample(stays, spot)
                        if now == -.infinity { break }
                        most = max(most, now)
                    }
                    // A little more than what catches, because the surface runs between the grid points.
                    result.value[at] = min(value[at], 0.1 - most * 1.6) - gap
                }
            }
        }
        return result
    }

    /// Only the largest connected part. The others go to whatever is next to them.
    func connected(_ grid: Grid, _ depth: [Float]) -> Field {
        var group = [Int32](repeating: 0, count: value.count), sizes = [0], result = self
        let steps = [1, -1, box.x, -box.x, box.x * box.y, -box.x * box.y]
        var solid = [Bool](repeating: false, count: value.count)
        for z in 1..<max(2, box.z - 1) { for y in 1..<max(2, box.y - 1) { for x in 1..<max(2, box.x - 1) where z < box.z && y < box.y && x < box.x {
            let at = (z * box.y + y) * box.x + x
            solid[at] = value[at] > 0 && depth[grid.index(x + low.x, y + low.y, z + low.z)] > 0
        } } }
        for start in value.indices where solid[start] && group[start] == 0 {
            let name = Int32(sizes.count)
            var queue = [start], size = 0
            group[start] = name
            while let at = queue.popLast() {
                size += 1
                for step in steps where at + step >= 0 && at + step < solid.count && solid[at + step] && group[at + step] == 0 { group[at + step] = name; queue.append(at + step) }
            }
            sizes.append(size)
        }
        guard sizes.count > 2, let largest = sizes.indices.max(by: { sizes[$0] < sizes[$1] }) else { return self }
        for at in value.indices where group[at] != 0 && group[at] != Int32(largest) { result.value[at] = -max(value[at], grid.cell * 0.3) }
        return result
    }

    /// Cut across the middle of its longest side.
    func halved(_ grid: Grid, _ depth: [Float]) -> (Field, Field)? {
        let points = points(grid, depth, skin: true, most: 2000)
        guard points.count > 60, let bounds = Mesh(points: points).bounds else { return nil }
        let size = bounds.size, axis = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2
        let middle = points.map { $0[axis] }.sorted()[points.count / 2]
        var one = self, two = self, at = 0
        for z in 0..<box.z {
            for y in 0..<box.y {
                for x in 0..<box.x {
                    let past = grid.place(x + low.x, y + low.y, z + low.z)[axis] - middle
                    one.value[at] = min(value[at], -past)
                    two.value[at] = min(value[at], past)
                    at += 1
                }
            }
        }
        return (one, two)
    }
}

/// For each grid point in or near the model, the two closest patches of its surface.
private struct Nearest {
    /// Indexes of patches, or -1.
    var first: [Int32], second: [Int32]
    var firstDistance: [Float], secondDistance: [Float]

    init?(_ grid: Grid, _ mesh: Mesh, _ patch: [Int32], only wanted: [Bool]?, progress: (Double) -> Void) {
        let count = grid.count, size = grid.size, cell = grid.cell, row = size.x, layer = size.x * size.y
        var one = [Int32](repeating: -1, count: count), two = one
        var oneSquare = [Float](repeating: .infinity, count: count), twoSquare = oneSquare
        // Points far outside don't matter.
        var matters = grid.inside

        func offer(_ face: Int32, _ at: Int, _ place: SIMD3<Float>) {
            if face == one[at] || face == two[at] { return }
            let t = mesh.triangles[Int(face)]
            let square = Self.square(place, mesh.points[Int(t.x)], mesh.points[Int(t.y)], mesh.points[Int(t.z)])
            let kind = patch[Int(face)]
            if one[at] >= 0, patch[Int(one[at])] == kind {
                if square < oneSquare[at] { one[at] = face; oneSquare[at] = square }
            } else if square < oneSquare[at] {
                two[at] = one[at]; twoSquare[at] = oneSquare[at]
                one[at] = face; oneSquare[at] = square
            } else if square < twoSquare[at] { two[at] = face; twoSquare[at] = square }
        }

        for (face, t) in mesh.triangles.enumerated() {
            let a = mesh.points[Int(t.x)], b = mesh.points[Int(t.y)], c = mesh.points[Int(t.z)]
            let from = ((pointwiseMin(pointwiseMin(a, b), c) - grid.origin) / cell).rounded(.down), to = ((pointwiseMax(pointwiseMax(a, b), c) - grid.origin) / cell).rounded(.up)
            let use = wanted?[Int(patch[face])] ?? true
            for z in max(0, Int(from.z) - 1)...min(size.z - 1, Int(to.z) + 1) {
                for y in max(0, Int(from.y) - 1)...min(size.y - 1, Int(to.y) + 1) {
                    for x in max(0, Int(from.x) - 1)...min(size.x - 1, Int(to.x) + 1) {
                        let at = grid.index(x, y, z)
                        matters[at] = true
                        if use { offer(Int32(face), at, grid.place(x, y, z)) }
                    }
                }
            }
        }

        // Passes the closest triangles on from point to point, in all eight directions.
        for pass in 0..<8 {
            if Task.isCancelled { return nil }
            let dx = pass & 1 == 0 ? 1 : -1, dy = pass & 2 == 0 ? 1 : -1, dz = pass & 4 == 0 ? 1 : -1
            let from = [dx, dy * row, dz * layer, dx + dy * row, dx + dz * layer, dy * row + dz * layer, dx + dy * row + dz * layer]
            for zz in 1..<size.z - 1 {
                let z = dz > 0 ? zz : size.z - 1 - zz
                for yy in 1..<size.y - 1 {
                    let y = dy > 0 ? yy : size.y - 1 - yy
                    for xx in 1..<size.x - 1 {
                        let x = dx > 0 ? xx : size.x - 1 - xx, at = grid.index(x, y, z)
                        guard matters[at] else { continue }
                        let place = grid.place(x, y, z)
                        for step in from {
                            let other = at - step
                            if one[other] >= 0 { offer(one[other], at, place) }
                            if two[other] >= 0 { offer(two[other], at, place) }
                        }
                    }
                }
            }
            progress(Double(pass + 1) / 8)
        }
        first = one.map { $0 < 0 ? -1 : patch[Int($0)] }
        second = two.map { $0 < 0 ? -1 : patch[Int($0)] }
        firstDistance = oneSquare.map { $0.isFinite ? $0.squareRoot() : cell * 10 }
        secondDistance = twoSquare.map { $0.isFinite ? $0.squareRoot() : 1000 }
    }

    /// The squared distance from a point to a triangle.
    private static func square(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float {
        func dot(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> Float { u.x * v.x + u.y * v.y + u.z * v.z }
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = dot(ab, ap), d2 = dot(ac, ap)
        if d1 <= 0, d2 <= 0 { return dot(ap, ap) }
        let bp = p - b, d3 = dot(ab, bp), d4 = dot(ac, bp)
        if d3 >= 0, d4 <= d3 { return dot(bp, bp) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 { let q = ap - ab * (d1 / (d1 - d3)); return dot(q, q) }
        let cp = p - c, d5 = dot(ab, cp), d6 = dot(ac, cp)
        if d6 >= 0, d5 <= d6 { return dot(cp, cp) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 { let q = ap - ac * (d2 / (d2 - d6)); return dot(q, q) }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { let q = bp - (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))); return dot(q, q) }
        let whole = 1 / (va + vb + vc), q = ap - ab * (vb * whole) - ac * (vc * whole)
        return dot(q, q)
    }
}

extension Mesh {
    /// The average direction of the sides that lie inside the original model, which get glued. Its length is near 1 for a flat side and near 0 when sides face all ways.
    fileprivate func gluedDirection(_ grid: Grid, _ near: Nearest) -> SIMD3<Float> {
        var sum = SIMD3<Float>.zero, total: Float = 0
        for t in triangles {
            let a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
            let at = ((a + b + c) / 3 - grid.origin) / grid.cell + 0.5
            // About how deep this triangle lies in the original.
            let index = grid.index(min(grid.size.x - 1, Int(at.x)), min(grid.size.y - 1, Int(at.y)), min(grid.size.z - 1, Int(at.z)))
            guard grid.inside[index], near.firstDistance[index] > grid.cell * 1.5 else { continue }
            let u = b - a, v = c - a, normal = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            sum += normal
            total += (normal * normal).sum().squareRoot()
        }
        return total > 0 ? sum / total : .zero
    }
}
