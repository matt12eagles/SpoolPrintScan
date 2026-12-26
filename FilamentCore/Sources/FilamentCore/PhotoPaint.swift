import Foundation

public extension FileColors {
    /// The colors of a photo put on the model it shows. Sides the photo doesn't show are guessed: from the other half when the
    /// model is the same on both sides, and else from the surface next to them. `seen` is the share of the surface the photo shows.
    static func from(_ photo: ObjectPhoto, on mesh: Mesh, pose: PhotoPose, most: Int = 6) -> (colors: FileColors, seen: Float)? {
        guard let stage = PhotoStage(mesh), most > 0 else { return nil }
        let side = min(420, max(160, Int(photo.reach * 2))), (faces, depth) = stage.drawn(pose, stage.seen(pose), side: side)
        var (cover, colors) = photo.square(side, filled: true)
        // A gap in the cutout is a part it left out only where the model has surface there. Else the photo shows what is behind the object.
        let cut = photo.square(side)
        var gap = cover.indices.map { cover[$0] > 0.5 && cut.cover[$0] <= 0.5 }
        for start in gap.indices where gap[start] {
            var hole = [start], at = 0, covered = 0
            gap[start] = false
            while at < hole.count {
                let here = hole[at]
                at += 1
                if faces[here] >= 0 { covered += 1 }
                for (next, inside) in [(here - 1, here % side > 0), (here + 1, here % side < side - 1), (here - side, here >= side), (here + side, here < side * (side - 1))] where inside && gap[next] { gap[next] = false; hole.append(next) }
            }
            if covered * 10 < hole.count * 9 { for here in hole { cover[here] = cut.cover[here]; colors[here] = cut.colors[here] } }
        }

        // Pixels where the model and the photo surely show the same thing: not at the outline, and not where one part hides another.
        let guardBand = max(1, side / 100)
        var used: [(face: Int, place: SIMD3<Double>, color: SIMD3<Double>)] = []
        for y in guardBand..<side - guardBand { for x in guardBand..<side - guardBand {
            let at = y * side + x
            guard faces[at] >= 0, cover[at] > 0.95 else { continue }
            var safe = true
            for next in [at - guardBand, at + guardBand, at - guardBand * side, at + guardBand * side] where cover[next] < 0.95 || faces[next] < 0 || abs(depth[next] - depth[at]) > 0.05 * Float(guardBand) { safe = false }
            if safe { let color = SIMD3<Double>(colors[at]); used.append((Int(faces[at]), ColorAreas.place(color), color)) }
        } }
        guard used.count > 50 else { return nil }

        // The few colors that make up the photo.
        var centers = ColorAreas.centers(used.map(\.place), [Double](repeating: 1, count: used.count), Double(used.count), most, apart: 420)
        func closest(_ place: SIMD3<Double>) -> Int { centers.indices.min { ColorAreas.gap(centers[$0], place) < ColorAreas.gap(centers[$1], place) }! }
        var kinds = used.map { closest($0.place) }
        let counts = kinds.reduce(into: [Int](repeating: 0, count: centers.count)) { $0[$1] += 1 }
        let kept = centers.indices.filter { counts[$0] * 250 >= used.count }
        centers = kept.isEmpty ? [centers[0]] : kept.map { centers[$0] }
        kinds = used.map { closest($0.place) }
        // A pale color and the same color in shade are one filament.
        let looks = centers.indices.map { kind -> (l: Double, a: Double, b: Double, weight: Int) in
            let own = used.indices.filter { kinds[$0] == kind }.map { used[$0].color }.sorted { $0.sum() < $1.sum() }
            guard !own.isEmpty else { return (0, 0, 0, 0) }
            let c = SIMD3<UInt8>(clamping: SIMD3<Int>(own[own.count / 2])), (l, a, b) = ColorDistance.lab(red: c.x, green: c.y, blue: c.z)
            return (l, a / (l + 16) * 70, b / (l + 16) * 70, own.count)
        }
        var home = Array(centers.indices)
        for kind in centers.indices.sorted(by: { looks[$0].weight > looks[$1].weight }) where home[kind] == kind {
            for other in centers.indices where other != kind && home[other] == other && looks[other].weight <= looks[kind].weight {
                let one = looks[kind], two = looks[other], tint = hypot(one.a - two.a, one.b - two.b), strength = min(hypot(one.a, one.b), hypot(two.a, two.b))
                // Shades of one strong hue can differ more. Near black, a hue says little.
                let hue = abs(remainder(atan2(one.b, one.a) - atan2(two.b, two.a), 2 * .pi)) * 180 / .pi
                if tint < (strength > 15 && hue < 12 && min(one.l, two.l) > 18 ? 14 : 6), abs(one.l - two.l) < (strength > 9 ? 32 : 14) { home[other] = kind }
            }
        }
        let own = Array(Set(home)).sorted()
        kinds = kinds.map { own.firstIndex(of: home[$0])! }
        centers = own.map { centers[$0] }
        // The better lit part of a color shows what the filament looks like.
        let hexes = centers.indices.map { kind -> String in
            let own = used.indices.filter { kinds[$0] == kind }.map { used[$0].color }.sorted { $0.sum() < $1.sum() }
            guard !own.isEmpty else { return "#808080" }
            let lit = own[(own.count * 55 / 100)...max(own.count * 55 / 100, own.count * 85 / 100 - 1)], mean = lit.reduce(.zero, +) / Double(lit.count)
            return String(format: "#%02X%02X%02X", Int(mean.x.rounded()), Int(mean.y.rounded()), Int(mean.z.rounded()))
        }
        let count = centers.count
        guard count > 1 else { return (FileColors(hexes: hexes, faces: [UInt8](repeating: 0, count: mesh.triangles.count)), 1) }

        // Votes per triangle, gathered per small patch of surface.
        let patches = SurfacePatches(stage)
        var votes = [Float](repeating: 0, count: patches.count * count), pixels = [Float](repeating: 0, count: patches.count), faceVotes = [Float](repeating: 0, count: mesh.triangles.count * count)
        let away = PhotoStage.Turned(pose).away
        for (item, kind) in zip(used, kinds) {
            // A surface seen edge-on is hard to place.
            let facing = max(0.05, -(stage.normals[item.face] * away).sum()), patch = Int(patches.of[item.face])
            votes[patch * count + kind] += facing
            pixels[patch] += facing
            faceVotes[item.face * count + kind] += facing
        }
        var trust = pixels.map { min(1, $0 / 6) }, seenArea: Float = 0
        for patch in 0..<patches.count {
            if trust[patch] > 0.3 { seenArea += patches.areas[patch] }
            if pixels[patch] > 0 { for kind in 0..<count { votes[patch * count + kind] /= pixels[patch] } }
        }
        let seen = seenArea / max(1e-9, patches.areas.reduce(0, +))
        if let twins = patches.twins(of: stage) {
            let (first, sure) = (votes, trust)
            for patch in 0..<patches.count where sure[patch] < 0.3 {
                let twin = Int(twins[patch])
                guard twin >= 0, sure[twin] > 0.3 else { continue }
                trust[patch] = sure[twin] * 0.5
                for kind in 0..<count { votes[patch * count + kind] = first[twin * count + kind] }
            }
        }
        // Each patch settles between what the photo says about it and what its neighbors are.
        var share = votes
        for patch in 0..<patches.count where trust[patch] == 0 { for kind in 0..<count { share[patch * count + kind] = 1 / Float(count) } }
        for _ in 0..<1500 {
            var largest: Float = 0
            for patch in 0..<patches.count {
                let near = patches.near[patch]
                guard !near.isEmpty else { continue }
                let hold = trust[patch] * 3
                for kind in 0..<count {
                    var sum = hold * votes[patch * count + kind]
                    for (other, weight) in near { sum += weight * share[Int(other) * count + kind] }
                    let next = sum / (hold + 1)
                    largest = max(largest, abs(next - share[patch * count + kind]))
                    share[patch * count + kind] = next
                }
            }
            if largest < 0.0005 { break }
        }

        // Borders follow the triangles themselves, not the patches.
        var result = patches.of.map { patch -> UInt8 in UInt8((0..<count).max { share[Int(patch) * count + $0] < share[Int(patch) * count + $1] }!) }
        for _ in 0..<6 {
            var changed = false
            for face in result.indices {
                let near = patches.beside[face]
                var best = result[face], most: Float = -1
                for kind in 0..<count {
                    var vote = faceVotes[face * count + kind] * 0.6 + share[Int(patches.of[face]) * count + kind] * 0.6
                    for corner in 0..<3 where near[corner] >= 0 && Int(result[Int(near[corner])]) == kind { vote += patches.flatness[face][corner] }
                    if vote > most { most = vote; best = UInt8(kind) }
                }
                if best != result[face] { result[face] = best; changed = true }
            }
            if !changed { break }
        }
        let present = Set(result).sorted(), order = Dictionary(uniqueKeysWithValues: present.enumerated().map { ($1, UInt8($0)) })
        return (FileColors(hexes: present.map { hexes[Int($0)] }, faces: result.map { order[$0]! }), seen)
    }
}

/// The surface cut into small, nearly flat patches.
struct SurfacePatches {
    /// The patch of each triangle.
    private(set) var of: [Int32]
    private(set) var areas: [Float] = []
    /// The patches next to each one. Their weights add up to 1, and are small across an edge.
    private(set) var near: [[(Int32, Float)]] = []
    /// The triangle across each side, or -1, and from 0 to 1 how flat the surface runs on there.
    private(set) var beside: [SIMD3<Int32>], flatness: [SIMD3<Float>]
    private var middles: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
    var count: Int { areas.count }

    init(_ stage: PhotoStage) {
        let triangles = stage.triangles, points = stage.points
        var sides: [UInt64: Int32] = [:]
        sides.reserveCapacity(triangles.count * 2)
        beside = [SIMD3<Int32>](repeating: SIMD3(repeating: -1), count: triangles.count)
        flatness = [SIMD3<Float>](repeating: .zero, count: triangles.count)
        for (face, t) in triangles.enumerated() {
            for corner in 0..<3 {
                let a = t[corner], b = t[(corner + 1) % 3], key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                guard let other = sides.removeValue(forKey: key) else { sides[key] = Int32(face * 3 + corner); continue }
                let face2 = Int(other) / 3, corner2 = Int(other) % 3
                beside[face][corner] = Int32(face2)
                beside[face2][corner2] = Int32(face)
                let bend = acos(max(-1, min(1, (stage.normals[face] * stage.normals[face2]).sum()))) * 180 / .pi
                let flat = 0.04 + 0.96 * exp(-(bend / 28) * (bend / 28))
                flatness[face][corner] = flat
                flatness[face2][corner2] = flat
            }
        }
        let sizes = triangles.map { t -> Float in
            let a = points[Int(t.x)], u = points[Int(t.y)] - a, v = points[Int(t.z)] - a
            let n = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            return (n * n).sum().squareRoot() / 2
        }
        let limit = sizes.reduce(0, +) / 4000
        of = [Int32](repeating: -1, count: triangles.count)
        for start in triangles.indices where of[start] < 0 {
            let id = Int32(areas.count), facing = stage.normals[start]
            var queue = [start], at = 0, area: Float = 0, middle = SIMD3<Float>.zero, normal = SIMD3<Float>.zero
            of[start] = id
            while at < queue.count {
                let face = queue[at], t = triangles[face]
                at += 1
                area += sizes[face]
                middle += (points[Int(t.x)] + points[Int(t.y)] + points[Int(t.z)]) / 3 * sizes[face]
                normal += stage.normals[face] * sizes[face]
                guard area < limit else { break }
                for corner in 0..<3 {
                    let other = Int(beside[face][corner])
                    if other >= 0, of[other] < 0, flatness[face][corner] > 0.7, (stage.normals[other] * facing).sum() > 0.85 || stage.normals[other] == .zero { of[other] = id; queue.append(other) }
                }
            }
            // Triangles that were lined up but not reached start patches of their own.
            for face in queue[at...] { of[face] = -1 }
            areas.append(area)
            middles.append(area > 0 ? middle / area : points[Int(triangles[start].x)])
            let length = (normal * normal).sum().squareRoot()
            normals.append(length > 0 ? normal / length : facing)
        }
        var links = [[Int32: Float]](repeating: [:], count: areas.count)
        for (face, t) in triangles.enumerated() {
            for corner in 0..<3 {
                let other = Int(beside[face][corner])
                guard other >= 0, of[other] != of[face] else { continue }
                let d = points[Int(t[(corner + 1) % 3])] - points[Int(t[corner])]
                links[Int(of[face])][of[other], default: 0] += (d * d).sum().squareRoot() * flatness[face][corner]
            }
        }
        near = links.map { list in
            let whole = list.values.reduce(0, +)
            return whole > 0 ? list.sorted { $0.key < $1.key }.map { ($0.key, $0.value / whole) } : []
        }
    }

    /// For a model that is the same on both sides, the patch opposite each one, -1 where there is none. Nil for other models.
    func twins(of stage: PhotoStage) -> [Int32]? {
        let cells: Float = 14
        func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>(((p + 1.5) * cells).rounded(.down)) }
        var grid: [SIMD3<Int32>: [Int32]] = [:]
        for (patch, middle) in middles.enumerated() { grid[cell(middle), default: []].append(Int32(patch)) }
        let whole = areas.reduce(0, +)
        var best: (share: Float, twins: [Int32])?
        for axis in 0...1 {
            for shift in stride(from: Float(-0.06), through: 0.06, by: 0.02) {
                var twins = [Int32](repeating: -1, count: count), matched: Float = 0
                for patch in 0..<count {
                    var place = middles[patch], way = normals[patch]
                    place[axis] = 2 * shift - place[axis]
                    way[axis] = -way[axis]
                    let home = cell(place)
                    var closest: Float = 0.07 * 0.07
                    for x in -1...1 { for y in -1...1 { for z in -1...1 {
                        for other in grid[home &+ SIMD3(Int32(x), Int32(y), Int32(z))] ?? [] {
                            let d = middles[Int(other)] - place, far = (d * d).sum()
                            if far < closest, (normals[Int(other)] * way).sum() > 0.6 { closest = far; twins[patch] = other }
                        }
                    } } }
                    if twins[patch] >= 0 { matched += areas[patch] }
                }
                if matched > (best?.share ?? 0) { best = (matched, twins) }
            }
        }
        return best.flatMap { $0.share > whole * 0.85 ? $0.twins : nil }
    }
}
