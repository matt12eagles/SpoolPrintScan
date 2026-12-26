import Foundation

/// A photo of a printed model, with the object cut out from what is behind it.
public struct ObjectPhoto: Sendable {
    public let width: Int, height: Int
    /// Row by row from the top.
    let colors: [SIMD3<Float>]
    /// How surely each pixel belongs to the object, from 0 to 1.
    let mask: [Float]
    /// The mask without its holes. A cutout sometimes leaves out a part that looks like the background.
    private let whole: [Float]
    /// The square around the object, in pixels: its middle and half its side.
    let middle: SIMD2<Float>, reach: Float

    /// `rgba` has four bytes per pixel and `mask` one. Nil when there is no object, or it fills almost nothing.
    public init?(rgba: [UInt8], mask bytes: [UInt8], width: Int, height: Int) {
        guard width > 16, height > 16, rgba.count >= width * height * 4, bytes.count >= width * height else { return nil }
        self.width = width
        self.height = height
        colors = (0..<width * height).map { SIMD3(Float(rgba[$0 * 4]), Float(rgba[$0 * 4 + 1]), Float(rgba[$0 * 4 + 2])) }
        let mask = bytes.prefix(width * height).map { Float($0) / 255 }
        self.mask = mask
        // Everything that can be reached from the picture's rim without crossing the object is background.
        var outside = [Bool](repeating: false, count: width * height), queue: [Int] = []
        func visit(_ at: Int) { if !outside[at], mask[at] <= 0.5 { outside[at] = true; queue.append(at) } }
        for x in 0..<width { visit(x); visit((height - 1) * width + x) }
        for y in 0..<height { visit(y * width); visit(y * width + width - 1) }
        while let at = queue.popLast() {
            if at % width > 0 { visit(at - 1) }
            if at % width < width - 1 { visit(at + 1) }
            if at >= width { visit(at - width) }
            if at < (height - 1) * width { visit(at + width) }
        }
        whole = mask.indices.map { outside[$0] ? mask[$0] : 1 }
        var low = SIMD2(width, height), high = SIMD2(-1, -1), count = 0
        for y in 0..<height { for x in 0..<width where mask[y * width + x] > 0.5 {
            count += 1
            low = SIMD2(min(low.x, x), min(low.y, y)); high = SIMD2(max(high.x, x), max(high.y, y))
        } }
        guard count > width * height / 200, high.x - low.x > 8, high.y - low.y > 8 else { return nil }
        middle = SIMD2(Float(low.x + high.x + 1) / 2, Float(low.y + high.y + 1) / 2)
        reach = Float(max(high.x - low.x, high.y - low.y) + 1) / 2 * 1.12
    }

    /// The square around the object at `side` pixels, averaged: how much of each pixel the object covers, and its color there.
    func square(_ side: Int, filled: Bool = false) -> (cover: [Float], colors: [SIMD3<Float>]) {
        let step = reach * 2 / Float(side), fine = max(1, Int(step.rounded(.up)))
        var cover = [Float](repeating: 0, count: side * side), result = [SIMD3<Float>](repeating: .zero, count: side * side)
        for y in 0..<side { for x in 0..<side {
            var sum = SIMD3<Float>.zero, weight: Float = 0
            for v in 0..<fine { for u in 0..<fine {
                let px = Int((middle.x - reach + (Float(x) + (Float(u) + 0.5) / Float(fine)) * step).rounded(.down)), py = Int((middle.y - reach + (Float(y) + (Float(v) + 0.5) / Float(fine)) * step).rounded(.down))
                guard px >= 0, py >= 0, px < width, py < height else { continue }
                let share = (filled ? whole : mask)[py * width + px]
                sum += colors[py * width + px] * share
                weight += share
            } }
            cover[y * side + x] = weight / Float(fine * fine)
            if weight > 0 { result[y * side + x] = sum / weight }
        } }
        return (cover, result)
    }
}

/// From where a photo of a model was taken.
public struct PhotoPose: Equatable, Sendable {
    /// Angles in degrees. `turn` spins the model on the plate, `rise` is how far the camera looks down, `roll` tilts the photo.
    public var turn: Float, rise: Float, roll: Float = 0
    /// One divided by the camera's distance in model radii. 0 is a view without perspective.
    public var near: Float = 0.2
    /// Where the model's middle is in the square around the object, from -1 to 1, and how large a radius of 1 is there.
    public var shift = SIMD2<Float>.zero, size: Float = 1
    /// How well the model covers the object in the photo, from 0 to 1.
    public internal(set) var match: Float = 0

    public init(turn: Float, rise: Float) { self.turn = turn; self.rise = rise }

    /// How far apart two viewing directions are, in degrees.
    func angle(to other: PhotoPose) -> Float {
        func way(_ p: PhotoPose) -> SIMD3<Float> { let t = p.turn * .pi / 180, e = p.rise * .pi / 180; return SIMD3(cos(e) * sin(t), cos(e) * cos(t), sin(e)) }
        return acos(max(-1, min(1, (way(self) * way(other)).sum()))) * 180 / .pi
    }
}

/// A model's triangles, centered and scaled to a radius of 1, seen from a pose.
struct PhotoStage {
    let points: [SIMD3<Float>], triangles: [SIMD3<UInt32>], normals: [SIMD3<Float>]

    init?(_ mesh: Mesh, like whole: Mesh? = nil) {
        guard let bounds = (whole ?? mesh).bounds, !mesh.triangles.isEmpty else { return nil }
        let radius = (bounds.size * bounds.size).sum().squareRoot() / 2
        guard radius > 0 else { return nil }
        let placed = mesh.points.map { ($0 - bounds.center) / radius }
        points = placed
        triangles = mesh.triangles
        normals = mesh.triangles.map { t in
            let a = placed[Int(t.x)], u = placed[Int(t.y)] - a, v = placed[Int(t.z)] - a
            let n = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x), length = (n * n).sum().squareRoot()
            return length > 0 ? n / length : .zero
        }
    }

    struct Turned {
        var right: SIMD3<Float>, up: SIMD3<Float>, away: SIMD3<Float>
        init(_ pose: PhotoPose) {
            let t = pose.turn * .pi / 180, e = pose.rise * .pi / 180, r = pose.roll * .pi / 180
            let x = SIMD3<Float>(cos(t), -sin(t), 0), y = SIMD3<Float>(sin(t), cos(t), 0), z = SIMD3<Float>(0, 0, 1)
            let up0 = y * sin(e) + z * cos(e)
            right = x * cos(r) + up0 * sin(r)
            up = up0 * cos(r) - x * sin(r)
            away = y * cos(e) - z * sin(e)
        }
    }

    /// Places on the photo's square, y pointing up, before `shift` and `size`, and the depth of each point.
    func seen(_ pose: PhotoPose) -> [SIMD3<Float>] {
        let way = Turned(pose)
        return points.map { p in
            let depth = (p * way.away).sum(), scale = 1 / (1 + pose.near * depth)
            return SIMD3((p * way.right).sum() * scale, (p * way.up).sum() * scale, depth)
        }
    }

    /// Moves and sizes the pose so the model fills the same box as the object.
    func fitted(_ pose: PhotoPose, to box: (low: SIMD2<Float>, high: SIMD2<Float>)) -> (PhotoPose, [SIMD3<Float>]) {
        let seen = seen(pose)
        var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
        for p in seen { low = SIMD2(min(low.x, p.x), min(low.y, p.y)); high = SIMD2(max(high.x, p.x), max(high.y, p.y)) }
        var result = pose
        let own = high - low, wanted = box.high - box.low
        result.size = (max(1e-6, wanted.x * wanted.y) / max(1e-6, own.x * own.y)).squareRoot()
        result.shift = (box.low + box.high) / 2 - (low + high) / 2 * result.size
        return (result, seen)
    }

    /// The triangle in front at each pixel of a square, -1 where there is none, and how far away it is.
    func drawn(_ pose: PhotoPose, _ seen: [SIMD3<Float>], side: Int) -> (faces: [Int32], depth: [Float]) {
        var faces = [Int32](repeating: -1, count: side * side), depth = [Float](repeating: .infinity, count: side * side)
        let half = Float(side) / 2
        let placed = seen.map { p in SIMD3((p.x * pose.size + pose.shift.x + 1) * half, (1 - p.y * pose.size - pose.shift.y) * half, p.z) }
        placed.withUnsafeBufferPointer { placed in
            for (face, t) in triangles.enumerated() {
                let a = placed[Int(t.x)], b = placed[Int(t.y)], c = placed[Int(t.z)]
                let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
                // Seen from behind. The picture's y runs down, so fronts turn the other way.
                guard area < 0 else { continue }
                let x0 = max(0, Int((min(a.x, b.x, c.x) - 0.5).rounded(.up))), x1 = min(side - 1, Int((max(a.x, b.x, c.x) - 0.5).rounded(.down)))
                let y0 = max(0, Int((min(a.y, b.y, c.y) - 0.5).rounded(.up))), y1 = min(side - 1, Int((max(a.y, b.y, c.y) - 0.5).rounded(.down)))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 {
                    let py = Float(y) + 0.5
                    for x in x0...x1 {
                        let px = Float(x) + 0.5
                        let u = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) / area, v = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) / area, w = 1 - u - v
                        guard u >= 0, v >= 0, w >= 0 else { continue }
                        let z = u * a.z + v * b.z + w * c.z
                        if z < depth[y * side + x] { depth[y * side + x] = z; faces[y * side + x] = Int32(face) }
                    }
                }
            }
        }
        return (faces, depth)
    }
}

extension Mesh {
    /// A rough copy with corners joined on a grid, for trying many views quickly.
    func coarse(cells: Int) -> Mesh {
        guard let bounds, triangles.count > 4000 else { return self }
        let cell = bounds.size.max() / Float(cells)
        var ids: [SIMD3<Int32>: UInt32] = [:], sums: [SIMD3<Float>] = [], counts: [Float] = []
        let place = points.map { p -> UInt32 in
            let key = SIMD3<Int32>((p - bounds.low) / cell)
            if let id = ids[key] { sums[Int(id)] += p; counts[Int(id)] += 1; return id }
            let id = UInt32(sums.count)
            ids[key] = id; sums.append(p); counts.append(1)
            return id
        }
        var result = Mesh(points: zip(sums, counts).map { $0 / $1 }), seen: Set<SIMD3<UInt32>> = []
        for t in triangles {
            var n = SIMD3(place[Int(t.x)], place[Int(t.y)], place[Int(t.z)])
            guard n.x != n.y, n.y != n.z, n.z != n.x else { continue }
            while n.x > n.y || n.x > n.z { n = SIMD3(n.y, n.z, n.x) }
            if seen.insert(n).inserted { result.triangles.append(n) }
        }
        return result.triangles.isEmpty ? self : result
    }
}

/// Finds from where a photo was taken by trying views of the model until its outline and edges cover those in the photo.
public struct PhotoFinder {
    private let photo: ObjectPhoto, stage: PhotoStage
    private struct Goal { var side: Int, cover: [Float], total: Float, edges: [Float], box: (low: SIMD2<Float>, high: SIMD2<Float>) }
    private let small: Goal, medium: Goal

    /// The model has to stand the way it does in the photo.
    public init?(_ mesh: Mesh, _ photo: ObjectPhoto) {
        guard let stage = PhotoStage(mesh.coarse(cells: 48), like: mesh) else { return nil }
        self.photo = photo
        self.stage = stage
        small = Self.goal(photo, 48)
        medium = Self.goal(photo, 96)
    }

    private static func goal(_ photo: ObjectPhoto, _ side: Int) -> Goal {
        let (cover, colors) = photo.square(side)
        var low = SIMD2<Float>(repeating: 1), high = SIMD2<Float>(repeating: -1), edges = [Float](repeating: 0, count: side * side)
        let places = colors.map { c -> SIMD3<Double> in ColorAreas.place(SIMD3<Double>(c)) }
        for y in 0..<side { for x in 0..<side where cover[y * side + x] > 0.5 {
            let p = SIMD2((Float(x) + 0.5) / Float(side) * 2 - 1, 1 - (Float(y) + 0.5) / Float(side) * 2), half = 1 / Float(side)
            low = SIMD2(min(low.x, p.x - half), min(low.y, p.y - half)); high = SIMD2(max(high.x, p.x + half), max(high.y, p.y + half))
            guard x + 1 < side, y + 1 < side, cover[y * side + x + 1] > 0.9, cover[(y + 1) * side + x] > 0.9 else { continue }
            let here = colors[y * side + x], across = colors[y * side + x + 1] - here, down = colors[(y + 1) * side + x] - here
            let light = ((across * across).sum() + (down * down).sum()).squareRoot() / 60
            let hue = Float((ColorAreas.gap(places[y * side + x], places[y * side + x + 1]) + ColorAreas.gap(places[y * side + x], places[(y + 1) * side + x])).squareRoot()) / 30
            edges[y * side + x] = min(1, max(light, hue))
        } }
        return Goal(side: side, cover: cover, total: cover.reduce(0, +), edges: blurred(edges, side), box: (low, high))
    }

    private static func blurred(_ values: [Float], _ side: Int) -> [Float] {
        var result = values
        for _ in 0..<2 {
            let last = result
            for y in 1..<side - 1 { for x in 1..<side - 1 {
                let at = y * side + x
                result[at] = (last[at] * 4 + (last[at - 1] + last[at + 1] + last[at - side] + last[at + side]) * 2 + last[at - side - 1] + last[at - side + 1] + last[at + side - 1] + last[at + side + 1]) / 16
            } }
        }
        return result
    }

    /// How well a view fits: the shared outline, and the edges inside it.
    private func score(_ pose: PhotoPose, _ seen: [SIMD3<Float>], _ goal: Goal, edges: Bool) -> (whole: Float, outline: Float) {
        let side = goal.side, (faces, depth) = stage.drawn(pose, seen, side: side)
        var both: Float = 0, own: Float = 0
        for at in faces.indices where faces[at] >= 0 { own += 1; both += goal.cover[at] }
        let outline = both / max(1, own + goal.total - both)
        guard edges, outline > 0.4 else { return (outline, outline) }
        var bends = [Float](repeating: 0, count: side * side)
        for y in 0..<side - 1 { for x in 0..<side - 1 {
            let at = y * side + x
            guard faces[at] >= 0 else { continue }
            var strongest: Float = 0
            for next in [at + 1, at + side] where faces[next] >= 0 {
                let bend = 1 - (stage.normals[Int(faces[at])] * stage.normals[Int(faces[next])]).sum(), step = abs(depth[at] - depth[next]) * Float(side) / 12
                strongest = max(strongest, min(1, max(bend * 1.5, step - 0.3)))
            }
            bends[at] = strongest
        } }
        bends = Self.blurred(bends, side)
        // How alike the two pictures of edges are, where both have the object.
        var n: Float = 0, a: Float = 0, b: Float = 0, aa: Float = 0, bb: Float = 0, ab: Float = 0
        for at in bends.indices where faces[at] >= 0 && goal.cover[at] > 0.9 {
            let p = bends[at], q = goal.edges[at]
            n += 1; a += p; b += q; aa += p * p; bb += q * q; ab += p * q
        }
        guard n > 20 else { return (outline, outline) }
        let spread = (max(0, aa - a * a / n) * max(0, bb - b * b / n)).squareRoot(), alike = spread > 1e-4 ? (ab - a * b / n) / spread : 0
        return (outline + 0.3 * max(0, alike), outline)
    }

    /// The views that fit best, best first, each clearly different from the ones before it.
    public func poses(_ count: Int = 4) -> [PhotoPose] {
        var tries: [(pose: PhotoPose, score: Float)] = []
        for rise in stride(from: Float(-10), through: 80, by: 10) {
            let steps = max(6, Int((36 * cos(rise * .pi / 180)).rounded()))
            for step in 0..<steps {
                let (pose, seen) = stage.fitted(PhotoPose(turn: Float(step) / Float(steps) * 360, rise: rise), to: small.box)
                tries.append((pose, score(pose, seen, small, edges: true).whole))
            }
        }
        tries.sort { $0.score > $1.score }
        var starts: [PhotoPose] = []
        for (pose, _) in tries where starts.count < 14 && starts.allSatisfy({ $0.angle(to: pose) > 12 }) { starts.append(pose) }
        var refined = starts.map { refine($0, small, step: 6, rounds: 5) }.sorted { $0.score > $1.score }
        refined = refined.prefix(7).map { refine($0.pose, medium, step: 2, rounds: 5) }.sorted { $0.score > $1.score }
        var result: [PhotoPose] = []
        for (pose, _) in refined where result.count < count && result.allSatisfy({ $0.angle(to: pose) > 15 }) { result.append(pose) }
        return result
    }

    /// The best view close to one the person chose.
    public func pose(near start: PhotoPose) -> PhotoPose {
        let (fitted, _) = stage.fitted(start, to: medium.box)
        return refine(refine(fitted, small, step: 5, rounds: 5).pose, medium, step: 1.5, rounds: 5).pose
    }

    private func refine(_ start: PhotoPose, _ goal: Goal, step: Float, rounds: Int) -> (pose: PhotoPose, score: Float) {
        var pose = start, best = score(pose, stage.seen(pose), goal, edges: true), reach = step
        for _ in 0..<rounds {
            var improved = true, sweeps = 0
            while improved, sweeps < 4 {
                improved = false
                sweeps += 1
                for change in 0..<7 {
                    for sign in [Float(1), -1] {
                        var next = pose
                        switch change {
                        case 0: next.turn += sign * reach
                        case 1: next.rise = min(89, max(-30, next.rise + sign * reach))
                        case 2: next.roll = min(25, max(-25, next.roll + sign * reach * 0.6))
                        case 3: next.near = min(0.45, max(0, next.near + sign * reach * 0.015))
                        case 4: next.size *= 1 + sign * reach * 0.006
                        case 5: next.shift.x += sign * reach * 0.008
                        default: next.shift.y += sign * reach * 0.008
                        }
                        // A turned model takes up another box, so the size and place follow.
                        if change < 4 { next = stage.fitted(next, to: goal.box).0 }
                        let found = score(next, stage.seen(next), goal, edges: true)
                        if found.whole > best.whole + 1e-4 { best = found; pose = next; improved = true; break }
                    }
                }
            }
            reach *= 0.5
        }
        pose.match = best.outline
        return (pose, best.whole)
    }
}
