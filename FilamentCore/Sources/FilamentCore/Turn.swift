import Foundation

/// A rotation in any direction. It never mirrors or resizes.
public struct Turn: Equatable, Sendable {
    /// Where the three axes end up.
    var x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)

    public static let none = Turn()
    private init() {}

    /// Counterclockwise when the axis points at you. The axis is 0 for x, 1 for y and 2 for z.
    public init(axis: Int, degrees: Float) {
        var along = SIMD3<Float>.zero
        along[axis] = 1
        self.init(around: along, radians: degrees * .pi / 180)
    }

    /// Around any direction, counterclockwise when it points at you.
    public init(around axis: SIMD3<Float>, degrees: Float) { self.init(around: axis.unit, radians: degrees * .pi / 180) }

    /// How far this turns, from 0 to 180.
    var degrees: Float { acos(max(-1, min(1, (x.x + y.y + z.z - 1) / 2))) * 180 / .pi }

    /// The shortest turn from one direction to another.
    init(from: SIMD3<Float>, to: SIMD3<Float>) {
        let a = from.unit, b = to.unit, across = a.cross(b), sine = across.length, cosine = (a * b).sum()
        if sine > 1e-6 { self.init(around: across / sine, radians: atan2(sine, cosine)) }
        else if cosine > 0 { self.init() }
        // Straight back: any axis at a right angle does it.
        else { self.init(around: a.cross(abs(a.x) < 0.8 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)).unit, radians: .pi) }
    }

    private init(around axis: SIMD3<Float>, radians: Float) {
        // Quarter turns stay exact.
        func snapped(_ value: Float) -> Float { abs(value) < 1e-6 ? 0 : abs(value) > 1 - 1e-7 ? value.rounded() : value }
        let c = snapped(cos(radians)), s = snapped(sin(radians))
        func turned(_ v: SIMD3<Float>) -> SIMD3<Float> { v * c + axis.cross(v) * s + axis * ((axis * v).sum() * (1 - c)) }
        x = turned(x); y = turned(y); z = turned(z)
    }

    public func callAsFunction(_ v: SIMD3<Float>) -> SIMD3<Float> { x * v.x + y * v.y + z * v.z }

    /// This turn and then another one.
    func then(_ next: Turn) -> Turn {
        var both = Turn()
        both.x = next(x).unit; both.y = next(y).unit; both.z = next(z).unit
        return both
    }

    var back: Turn {
        var other = Turn()
        other.x = SIMD3(x.x, y.x, z.x); other.y = SIMD3(x.y, y.y, z.y); other.z = SIMD3(x.z, y.z, z.z)
        return other
    }

    var isNone: Bool { (x - SIMD3(1, 0, 0)).length + (y - SIMD3(0, 1, 0)).length < 1e-3 }
}

private extension SIMD3<Float> {
    var length: Float { (self * self).sum().squareRoot() }
    var unit: SIMD3<Float> { let l = length; return l > 0 ? self / l : self }
    func cross(_ o: SIMD3<Float>) -> SIMD3<Float> { SIMD3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x) }
}

extension Mesh {
    public func turned(by turn: Turn) -> Mesh { turned { turn($0) } }

    /// Which way the surface faces around a place on it. Small bumps next to the tapped triangle are evened out.
    public func facing(_ triangle: Int, near place: SIMD3<Float>) -> SIMD3<Float>? {
        guard triangles.indices.contains(triangle), let size = bounds?.size else { return nil }
        // Twice the area long.
        func normal(_ t: SIMD3<UInt32>) -> SIMD3<Float> { let a = points[Int(t.x)]; return (points[Int(t.y)] - a).cross(points[Int(t.z)] - a) }
        let main = normal(triangles[triangle]).unit, reach = size.length * 0.04
        guard main.length > 0 else { return nil }
        var sum = normal(triangles[triangle])
        for (at, t) in triangles.enumerated() where at != triangle {
            let middle = (points[Int(t.x)] + points[Int(t.y)] + points[Int(t.z)]) / 3
            guard (middle - place).length < reach else { continue }
            let next = normal(t)
            if (next.unit * main).sum() > 0.9 { sum += next }
        }
        return sum.unit
    }

    /// How much of the surface lies on the plate, and how much hangs over it steeply enough to need supports.
    /// `near` is how far above the plate still counts as touching.
    func footing(after turn: Turn, near: Float) -> (contact: Float, hanging: Float) {
        // Only heights and the size of each triangle matter.
        let up = turn.back(SIMD3(0, 0, 1)), heights = points.map { ($0 * up).sum() }
        guard let low = heights.min() else { return (0, 0) }
        var contact: Float = 0, hanging: Float = 0
        for t in triangles {
            let a = Int(t.x), b = Int(t.y), c = Int(t.z)
            let normal = (points[b] - points[a]).cross(points[c] - points[a]), down = -(normal * up).sum()
            guard down > 0 else { continue }
            let size = normal.length
            if max(heights[a], heights[b], heights[c]) - low <= near { contact += down / 2 }
            else if down > size * 0.71 { hanging += down / 2 }
        }
        return (contact, hanging)
    }

    /// The turn to the side with the most plate contact. Overhangs count against a side, and the nearest of equal sides wins.
    func steadiest(near: Float) -> Turn {
        // The largest flat areas, and straight and slanted directions for models that stand on legs or have no flat side.
        var flats: [SIMD3<Int32>: SIMD3<Float>] = [:]
        for t in triangles {
            let a = points[Int(t.x)], normal = (points[Int(t.y)] - a).cross(points[Int(t.z)] - a), size = normal.length
            guard size > 0 else { continue }
            flats[SIMD3<Int32>((normal / size * 6).rounded(.toNearestOrAwayFromZero)), default: .zero] += normal
        }
        var sides = flats.values.sorted { $0.length > $1.length }.prefix(24).map { $0 }
        for x in -1...1 { for y in -1...1 { for z in -1...1 where (x, y, z) != (0, 0, 0) { sides.append(SIMD3(Float(x), Float(y), Float(z))) } } }
        let options = sides.map { side -> (turn: Turn, score: Float) in
            let turn = laying(side), foot = footing(after: turn, near: near)
            return (turn, foot.contact - 0.2 * foot.hanging)
        }
        guard let best = options.map(\.score).max() else { return .none }
        let close = max(abs(best) * 0.02, 1e-3)
        return options.filter { $0.score >= best - close }.min { $0.turn.degrees < $1.turn.degrees }!.turn
    }

    /// The turn that lays this side down, and then tips the model as little as it takes to rest on three points.
    func laying(_ side: SIMD3<Float>) -> Turn {
        let down = Turn(from: side, to: SIMD3(0, 0, -1))
        var set = points.map { down($0) }, whole = down
        guard let foot = set.min(by: { $0.z < $1.z }), let size = bounds?.size.length, size > 0 else { return down }
        let near = size * 1e-4
        for at in set.indices { set[at] -= foot }

        func tip(from: SIMD3<Float>, to: SIMD3<Float>) {
            let step = Turn(from: from, to: to)
            whole = whole.then(step)
            for at in set.indices { set[at] = step(set[at]) }
        }
        // Tips over the foot until a second point touches.
        var least = Float.infinity, second = SIMD3<Float>.zero
        for p in set {
            let flat = SIMD3(p.x, p.y, 0).length
            guard flat > near || p.z > near else { continue }
            let angle = atan2(p.z, flat)
            if angle < least || angle == least && flat > second.length { least = angle; second = p }
        }
        guard least.isFinite, SIMD3(second.x, second.y, 0).length > near else { return whole }
        let along = SIMD3(second.x, second.y, 0).unit
        tip(from: second, to: along)
        // Then over the line through both until a third one does.
        let side = SIMD3<Float>(-along.y, along.x, 0)
        least = .infinity
        var third = SIMD3<Float>.zero
        for p in set {
            let away = (p * side).sum()
            guard abs(away) > near || p.z > near else { continue }
            let angle = atan2(max(0, p.z), abs(away))
            if angle < least { least = angle; third = side * away + SIMD3(0, 0, max(0, p.z)) }
        }
        if least.isFinite, SIMD3(third.x, third.y, 0).length > near { tip(from: third, to: SIMD3(third.x, third.y, 0)) }
        return whole
    }
}
