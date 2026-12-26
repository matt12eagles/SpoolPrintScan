import Foundation

public extension Mesh {
    /// The area of a level cut through a closed model, in square millimeters.
    func section(at height: Float) -> Float {
        var twice: Double = 0
        for t in triangles {
            let corners = [points[Int(t.x)], points[Int(t.y)], points[Int(t.z)]]
            guard corners.contains(where: { $0.z < height }) else { continue }
            // The part of the triangle below the cut, seen from above. All of them together leave out exactly the cut's own area.
            var below: [SIMD2<Double>] = []
            for at in 0..<3 {
                let a = corners[at], b = corners[(at + 1) % 3]
                if a.z < height { below.append(SIMD2(Double(a.x), Double(a.y))) }
                if (a.z < height) != (b.z < height) {
                    let share = Double((height - a.z) / (b.z - a.z))
                    below.append(SIMD2(Double(a.x), Double(a.y)) * (1 - share) + SIMD2(Double(b.x), Double(b.y)) * share)
                }
            }
            for at in below.indices {
                let a = below[at], b = below[(at + 1) % below.count]
                twice += a.x * b.y - b.x * a.y
            }
        }
        return Float(abs(twice) / 2)
    }

    /// True when the capture box most likely cut a side off this scan.
    var isCutOff: Bool { flatCut() > 0.05 }

    /// The largest perfectly flat area on a side or the top, as a share of that side. The edge of the capture box leaves one where it
    /// cuts through a scan. A flat side of a real object always comes out a little uneven. The bottom doesn't count.
    func flatCut() -> Float {
        guard let bounds, bounds.size.min() > 0 else { return 0 }
        // A few points can stick out past the cut, so it may lie a little inside the edge.
        let reach = bounds.size.max() * 0.01, thickness = bounds.size.max() * 0.001, facing = cos(Float.pi / 36)
        var largest: Float = 0
        for (axis, isLow) in [(0, true), (0, false), (1, true), (1, false), (2, false)] {
            let edge = isLow ? bounds.low[axis] : bounds.high[axis], a = (axis + 1) % 3, b = (axis + 2) % 3
            var found: [(depth: Float, area: Float)] = []
            for t in triangles {
                let p = points[Int(t.x)], q = points[Int(t.y)], r = points[Int(t.z)]
                let depth = abs((p[axis] + q[axis] + r[axis]) / 3 - edge)
                guard depth <= reach else { continue }
                let u = q - p, v = r - p
                let normal = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                let length = (normal * normal).sum().squareRoot(), out = isLow ? -normal[axis] : normal[axis]
                if length > 0, out >= length * facing { found.append((depth, out / 2)) }
            }
            found.sort { $0.depth < $1.depth }
            var from = 0, area: Float = 0
            for at in found.indices {
                area += found[at].area
                while found[at].depth - found[from].depth > thickness { area -= found[from].area; from += 1 }
                largest = max(largest, area / (bounds.size[a] * bounds.size[b]))
            }
        }
        return largest
    }

    /// Whether a scan that was built again past its box can take the place of this one: the cut is gone and no table came along.
    /// It may be narrower, because photos that didn't line up can leave the first model doubled.
    func isMended(by other: Mesh) -> Bool {
        guard let old = bounds, let new = other.bounds, !other.triangles.isEmpty else { return false }
        return other.flatCut() < flatCut() / 2 && (0..<3).allSatisfy { new.size[$0] > old.size[$0] * 0.7 && new.size[$0] < old.size[$0] * 1.35 }
    }

    /// How much to cut off the bottom so a model with a slightly rounded base sticks to the plate. Nil when it already stands well.
    func baseCut() -> (touching: Float, cut: Float)? {
        guard let bounds, bounds.size.z > 4 else { return nil }
        let touching = section(at: bounds.low.z + 0.2), reach = min(4, bounds.size.z * 0.08), wide = section(at: bounds.low.z + reach)
        guard wide > touching + 80, touching < wide * 0.2 else { return nil }
        for step in 1...20 {
            let height = reach * Float(step) / 20
            if section(at: bounds.low.z + height) >= wide * 0.5 { return (touching, height) }
        }
        return nil
    }

    /// Copies one half of the model onto the other, for an object that is the same on both sides.
    /// `axis` is 0 to mirror left and right, 1 for front and back. `at` is where the middle is, from 0 to 1 across the model.
    func mirrored(axis: Int, keepingLow: Bool, at: Float = 0.5) -> Mesh? {
        guard let bounds, axis == 0 || axis == 1 else { return nil }
        let middle = bounds.low[axis] + bounds.size[axis] * at
        let (half, onCut) = clipped(axis: axis, at: middle, keepingLow: keepingLow)
        guard !half.triangles.isEmpty else { return nil }
        var result = half
        var twin = [UInt32](repeating: 0, count: half.points.count)
        for point in half.points.indices {
            // Points on the cut belong to both halves, which joins them without a seam.
            if onCut[point] { twin[point] = UInt32(point); continue }
            twin[point] = UInt32(result.points.count)
            var other = half.points[point]
            other[axis] = 2 * middle - other[axis]
            result.points.append(other)
            if !half.colors.isEmpty { result.colors.append(half.colors[point]) }
        }
        // A mirrored triangle has to run the other way around to keep facing out.
        result.triangles += half.triangles.map { SIMD3(twin[Int($0.x)], twin[Int($0.z)], twin[Int($0.y)]) }
        return result
    }

    /// Cuts a slice off the bottom, so the model stands flat on the print plate.
    func flatBase(cutting height: Float) -> Mesh? {
        guard let bounds, height > 0, height < bounds.size.z else { return nil }
        let level = bounds.low.z + height
        let half = clipped(axis: 2, at: level, keepingLow: false).mesh
        guard !half.triangles.isEmpty else { return nil }
        var result = half.closingHoles()
        for point in half.points.count..<max(half.points.count, result.points.count) where abs(result.points[point].z - level) < 0.001 { result.points[point].z = level }
        return result
    }

    /// The part of the model on one side of a plane, open where it was cut, and which of its points lie on the cut.
    private func clipped(axis: Int, at level: Float, keepingLow: Bool) -> (mesh: Mesh, onCut: [Bool]) {
        let near = max(0.0005, (bounds?.size.max() ?? 0) * 1e-5)
        let height = points.map { point -> Float in
            let above = keepingLow ? level - point[axis] : point[axis] - level
            return abs(above) < near ? 0 : above
        }
        var result = Mesh(), onCut: [Bool] = []
        var kept = [UInt32?](repeating: nil, count: points.count), crossings: [SIMD2<UInt32>: UInt32] = [:]
        func add(_ point: SIMD3<Float>, _ color: SIMD3<UInt8>?, cut: Bool) -> UInt32 {
            var place = point
            if cut { place[axis] = level }
            result.points.append(place)
            if let color { result.colors.append(color) }
            onCut.append(cut)
            return UInt32(result.points.count - 1)
        }
        func keep(_ at: UInt32) -> UInt32 {
            if let id = kept[Int(at)] { return id }
            let id = add(points[Int(at)], colors.isEmpty ? nil : colors[Int(at)], cut: height[Int(at)] == 0)
            kept[Int(at)] = id
            return id
        }
        func cross(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let from = min(a, b), to = max(a, b)
            if let id = crossings[SIMD2(from, to)] { return id }
            let share = height[Int(from)] / (height[Int(from)] - height[Int(to)])
            let color = colors.isEmpty ? nil : SIMD3<UInt8>(clamping: SIMD3<Int>((SIMD3<Float>(colors[Int(from)]) * (1 - share) + SIMD3<Float>(colors[Int(to)]) * share)))
            let id = add(points[Int(from)] * (1 - share) + points[Int(to)] * share, color, cut: true)
            crossings[SIMD2(from, to)] = id
            return id
        }
        for t in triangles {
            let corners = [t.x, t.y, t.z], heights = corners.map { height[Int($0)] }
            guard heights.contains(where: { $0 > 0 }) else { continue }
            var outline: [UInt32] = []
            for at in 0..<3 {
                let next = (at + 1) % 3
                if heights[at] >= 0 { outline.append(keep(corners[at])) }
                if heights[at] * heights[next] < 0 { outline.append(cross(corners[at], corners[next])) }
            }
            for at in 1..<max(1, outline.count - 1) { result.triangles.append(SIMD3(outline[0], outline[at], outline[at + 1])) }
        }
        return (result, onCut)
    }

    /// Where the surface crosses evenly spaced levels, as short lines.
    private func levels() -> (lines: [[(SIMD2<Float>, SIMD2<Float>)]], low: Float, step: Float)? {
        guard let bounds, bounds.size.z > 0 else { return nil }
        let bands = min(160, max(12, Int(bounds.size.z / 0.8)))
        var lines = [[(SIMD2<Float>, SIMD2<Float>)]](repeating: [], count: bands)
        let low = bounds.low.z, step = bounds.size.z / Float(bands)
        for t in triangles {
            let p = [points[Int(t.x)], points[Int(t.y)], points[Int(t.z)]]
            let bottom = min(p[0].z, p[1].z, p[2].z), top = max(p[0].z, p[1].z, p[2].z)
            let first = max(0, Int(((bottom - low) / step - 0.5).rounded(.up))), last = min(bands - 1, Int(((top - low) / step - 0.5).rounded(.down)))
            guard first <= last else { continue }
            for band in first...last {
                let level = low + (Float(band) + 0.5) * step
                var ends: [SIMD2<Float>] = []
                for at in 0..<3 {
                    let a = p[at], b = p[(at + 1) % 3]
                    guard (a.z < level) != (b.z < level) else { continue }
                    let share = (level - a.z) / (b.z - a.z)
                    ends.append(SIMD2(a.x + (b.x - a.x) * share, a.y + (b.y - a.y) * share))
                }
                if ends.count == 2 { lines[band].append((ends[0], ends[1])) }
            }
        }
        return (lines, low, step)
    }

    /// The model's outline as if it had been turned on a wheel. `unevenness` says how far the surface
    /// usually is from round, as a share of the radius.
    private func turnedOutline() -> (middle: SIMD2<Float>, radii: [Float?], unevenness: Float, low: Float, step: Float)? {
        guard let (lines, low, step) = levels() else { return nil }
        let circles = lines.map { Self.circle(through: $0.flatMap { [$0.0, $0.1] }) }
        let widest = circles.compactMap { $0?.radius }.sorted()
        guard !widest.isEmpty else { return nil }
        let large = circles.compactMap { $0 }.filter { $0.radius > widest[widest.count / 2] * 0.5 }
        guard !large.isEmpty else { return nil }
        let middle = SIMD2(large.map(\.center.x).sorted()[large.count / 2], large.map(\.center.y).sorted()[large.count / 2])

        // The outermost surface in each direction. The middle value ignores a handle, a dent or a hole.
        let rays = 72
        var outline: [Float?] = [], unevenness: [Float] = []
        for band in lines {
            var reach = [Float](repeating: 0, count: rays)
            for (a, b) in band {
                let p = a - middle, q = b - middle
                let cross = p.x * q.y - p.y * q.x
                let from = atan2(p.y, p.x)
                var turn = atan2(q.y, q.x) - from
                if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
                let unit = 2 * Float.pi / Float(rays), start = min(from, from + turn), end = max(from, from + turn)
                let first = Int((start / unit).rounded(.up)), last = Int((end / unit).rounded(.down))
                guard first <= last, abs(cross) > 1e-9 else { continue }
                for ray in first...last {
                    let way = SIMD2(cos(Float(ray) * unit), sin(Float(ray) * unit)), along = q - p
                    let distance = cross / (way.x * along.y - way.y * along.x)
                    let slot = ((ray % rays) + rays) % rays
                    if distance.isFinite, distance > reach[slot] { reach[slot] = distance }
                }
            }
            let hits = reach.filter { $0 > 0 }.sorted()
            guard hits.count >= rays / 2 else { outline.append(nil); continue }
            let radius = hits[hits.count / 2], off = hits.map { abs($0 - radius) }.sorted()
            outline.append(radius)
            unevenness.append(off[off.count / 2] / radius)
        }
        guard let first = outline.firstIndex(where: { $0 != nil }), let last = outline.lastIndex(where: { $0 != nil }), last - first >= lines.count / 2 else { return nil }
        return (middle, outline, unevenness.sorted()[unevenness.count / 2], low, step)
    }

    /// Where the middle of an object that is the same on both sides lies, from 0 to 1 across the model, going by its good side.
    /// Nil when no middle fits.
    func middleLine(axis: Int, keepingLow: Bool) -> Float? {
        guard axis == 0 || axis == 1, let bounds, bounds.size[axis] > 0, let lines = levels()?.lines else { return nil }
        let half = bounds.center[axis], other = 1 - axis
        // A round object: its middle is that of the circles through the good side, even when the other side is cut off or bulges.
        let circles = lines.compactMap { band -> (center: SIMD2<Float>, radius: Float, off: Float)? in
            let good = band.flatMap { [$0.0, $0.1] }.filter { ($0[axis] < half) == keepingLow }
            guard let circle = Self.circle(through: good) else { return nil }
            let off = good.map { abs((($0 - circle.center) * ($0 - circle.center)).sum().squareRoot() - circle.radius) }.sorted()
            return (circle.center, circle.radius, off[off.count * 3 / 4] / circle.radius)
        }
        if circles.count >= lines.count / 2 {
            let radius = circles.map(\.radius).sorted()[circles.count / 2], large = circles.filter { $0.radius > radius * 0.5 && $0.radius < radius * 2 }
            let middle = large.map { $0.center[axis] }.sorted()[large.count / 2], uneven = large.map(\.off).sorted()[large.count / 2]
            let drift = large.map { abs($0.center[axis] - middle) }.sorted()[large.count / 2]
            let at = (middle - bounds.low[axis]) / bounds.size[axis]
            if uneven < 0.04, drift < radius * 0.05, at > 0.2, at < 0.8 { return at }
        }
        // Anything else: halfway between its two outer surfaces, in the middle one of many places. Dents and bumps are in the minority.
        let columns = 40, width = bounds.size[other] / Float(columns)
        guard width > 0 else { return nil }
        var halfway: [Float] = []
        for band in lines {
            var low = [Float](repeating: .infinity, count: columns), high = [Float](repeating: -.infinity, count: columns)
            for (a, b) in band {
                let (p, q) = a[other] < b[other] ? (a, b) : (b, a)
                let first = max(0, Int(((p[other] - bounds.low[other]) / width - 0.5).rounded(.up))), last = min(columns - 1, Int(((q[other] - bounds.low[other]) / width - 0.5).rounded(.down)))
                guard first <= last, q[other] > p[other] else { continue }
                for column in first...last {
                    let share = (bounds.low[other] + (Float(column) + 0.5) * width - p[other]) / (q[other] - p[other])
                    let place = p[axis] + (q[axis] - p[axis]) * share
                    low[column] = min(low[column], place)
                    high[column] = max(high[column], place)
                }
            }
            for column in 0..<columns where low[column] < high[column] { halfway.append((low[column] + high[column]) / 2) }
        }
        guard halfway.count >= columns else { return nil }
        let middle = halfway.sorted()[halfway.count / 2], drift = halfway.map { abs($0 - middle) }.sorted()[halfway.count / 2]
        let at = (middle - bounds.low[axis]) / bounds.size[axis]
        return drift < bounds.size[axis] * 0.08 && at > 0.2 && at < 0.8 ? at : nil
    }

    /// Takes the small waves out of an outline and keeps its corners, such as the edge of a cap.
    private static func smoothed(_ radii: [Float], reach: Int = 4) -> [Float] {
        /// The value at `at` of the best straight line through the given places, and how far they are from it.
        func line(_ range: ClosedRange<Int>, at: Int) -> (value: Float, off: Float) {
            let n = Float(range.count), x = Float(range.lowerBound + range.upperBound) / 2, y = range.reduce(0) { $0 + radii[$1] } / n
            var xx: Float = 0, xy: Float = 0
            for i in range { xx += (Float(i) - x) * (Float(i) - x); xy += (Float(i) - x) * (radii[i] - y) }
            let slope = xx > 0 ? xy / xx : 0
            let off = range.reduce(Float(0)) { let d = radii[$1] - y - slope * (Float($1) - x); return $0 + d * d } / max(1, n - 2)
            return (y + slope * (Float(at) - x), off.squareRoot())
        }
        guard radii.count > reach * 2 else { return radii }
        return radii.indices.map { at in
            let around = min(reach, at, radii.count - 1 - at)
            let whole = around >= 2 ? line(at - around...at + around, at: at) : nil
            let sides = [at >= reach ? line(at - reach...at, at: at) : nil, at + reach < radii.count ? line(at...at + reach, at: at) : nil].compactMap { $0 }
            guard let side = sides.min(by: { $0.off < $1.off }) else { return radii[at] }
            // Near a corner one side alone is much straighter than both together.
            guard let whole, whole.off < max(side.off * 2.5, 0.05) else { return max(0.05, side.value) }
            return max(0.05, whole.value)
        }
    }

    /// A clean solid made by spinning the model's outline, for bottles, cups and vases that stand upright.
    /// Handles and anything else that sticks out on one side disappear. Nil when the model isn't round.
    func madeRound(sides: Int = 96) -> Mesh? {
        guard let (middle, outline, unevenness, low, step) = turnedOutline(), unevenness < 0.1,
              let first = outline.firstIndex(where: { $0 != nil }), let last = outline.lastIndex(where: { $0 != nil }) else { return nil }
        let bands = outline.count
        var radii: [Float] = []
        for band in first...last { radii.append(outline[band] ?? radii.last ?? 0) }
        // Removes single bumps in the outline, and keeps its corners.
        radii = radii.indices.map { at in
            guard at > 0, at < radii.count - 1 else { return radii[at] }
            return [radii[at - 1], radii[at], radii[at + 1]].sorted()[1]
        }
        radii = Self.smoothed(radii)

        var paint = [SIMD3<Float>](repeating: .zero, count: bands), painted = [Float](repeating: 0, count: bands)
        for (point, color) in zip(points, colors) {
            let band = min(bands - 1, max(0, Int((point.z - low) / step)))
            paint[band] += SIMD3<Float>(color)
            painted[band] += 1
        }
        var result = Mesh(), shade = SIMD3<UInt8>(repeating: 128)
        func add(_ radius: Float, _ height: Float, _ band: Int) {
            if painted[band] > 0 { shade = SIMD3<UInt8>(clamping: SIMD3<Int>(paint[band] / painted[band])) }
            for side in 0..<sides {
                let angle = Float(side) / Float(sides) * 2 * .pi
                result.points.append(SIMD3(middle.x + radius * cos(angle), middle.y + radius * sin(angle), height))
                if !colors.isEmpty { result.colors.append(shade) }
            }
        }
        for (at, radius) in radii.enumerated() {
            // The ends reach the model's full height.
            let height = at == 0 ? low + Float(first) * step : at == radii.count - 1 ? low + Float(last + 1) * step : low + (Float(first + at) + 0.5) * step
            add(radius, height, first + at)
        }
        for ring in 0..<radii.count - 1 {
            for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides), up = UInt32(sides)
                result.triangles += [SIMD3(a, b, b + up), SIMD3(a, b + up, a + up)]
            }
        }
        return result.closingHoles()
    }

    /// The circle that fits most of the points, leaving out ones far from it, such as a handle.
    private static func circle(through all: [SIMD2<Float>]) -> (center: SIMD2<Float>, radius: Float)? {
        guard all.count >= 12 else { return nil }
        let origin = all.reduce(.zero, +) / Float(all.count)
        var used = all.map { SIMD2<Double>($0 - origin) }, best: (SIMD2<Double>, Double)?
        for _ in 0..<8 {
            // Least squares for x² + y² = 2ax + 2by + c.
            var xx = 0.0, xy = 0.0, yy = 0.0, x = 0.0, y = 0.0, xz = 0.0, yz = 0.0, z = 0.0
            let n = Double(used.count)
            for p in used {
                let s = p.x * p.x + p.y * p.y
                xx += p.x * p.x; xy += p.x * p.y; yy += p.y * p.y; x += p.x; y += p.y; xz += p.x * s; yz += p.y * s; z += s
            }
            let a = xx - x * x / n, b = xy - x * y / n, c = yy - y * y / n, d = (xz - x * z / n) / 2, e = (yz - y * z / n) / 2
            let area = a * c - b * b
            guard area > 1e-9 else { break }
            let center = SIMD2((d * c - e * b) / area, (a * e - b * d) / area)
            let distances = used.map { (($0 - center) * ($0 - center)).sum().squareRoot() }
            let radius = distances.sorted()[distances.count / 2]
            best = (center, radius)
            let off = distances.map { abs($0 - radius) }, limit = max(off.sorted()[off.count / 2] * 2.5, radius * 0.01)
            let next = zip(used, off).filter { $1 <= limit }.map(\.0)
            guard next.count >= 12, next.count < used.count else { break }
            used = next
        }
        return best.map { (origin + SIMD2<Float>($0.0), Float($0.1)) }
    }
}
