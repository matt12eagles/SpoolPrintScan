import Foundation

/// Which filament each triangle of a model prints in.
public struct Paint: Equatable, Sendable {
    /// One entry per triangle: an index into `rolls`.
    public var areas: [UInt8]
    public var rolls: [Roll]

    public struct Roll: Hashable, Sendable {
        public var colorName: String
        public var hex: String

        public init(colorName: String, hex: String) {
            self.colorName = colorName
            self.hex = hex
        }
    }

    public init(areas: [UInt8], rolls: [Roll]) {
        self.areas = areas
        self.rolls = rolls
    }

    /// Areas that print in the same roll become one, and rolls that nothing prints in are dropped.
    public var joined: Paint {
        var kept: [Roll] = []
        let used = Set(areas)
        let place = rolls.enumerated().map { index, roll -> UInt8 in
            guard used.contains(UInt8(index)) else { return 0 }
            if let at = kept.firstIndex(of: roll) { return UInt8(at) }
            kept.append(roll)
            return UInt8(kept.count - 1)
        }
        return Paint(areas: areas.map { place[Int($0)] }, rolls: kept)
    }
}

/// A scan's many colors gathered into a few clean areas, one per filament.
public struct ColorAreas: Equatable, Sendable {
    /// The scanned color of each area, largest area first.
    public private(set) var colors: [PhotoColor]
    /// The area each point of the model belongs to.
    public private(set) var points: [UInt8]

    public static let most = 10

    /// For a file with colors of its own, the area of each triangle. `points` and `pull` are then empty and nothing is cut.
    public private(set) var faces: [UInt8] = []

    /// The colors of a file, exactly where the file has them. With more than `count`, those that matter least join the one they look most like.
    public init?(_ file: FileColors, on mesh: Mesh, count: Int) {
        guard file.faces.count == mesh.triangles.count, count > 0 else { return nil }
        var shares = [Double](repeating: 0, count: file.hexes.count)
        for (face, t) in zip(file.faces, mesh.triangles) { shares[Int(face)] += Double(mesh.area(of: t)) }
        let whole = shares.reduce(0, +)
        guard whole > 0 else { return nil }
        let places = file.hexes.map { hex -> SIMD3<Double> in
            let value = Int(hex.dropFirst(), radix: 16) ?? 0
            return Self.place(SIMD3(Double(value >> 16 & 255), Double(value >> 8 & 255), Double(value & 255)))
        }
        var home = Array(shares.indices), kept = shares.indices.filter { shares[$0] > 0 }
        while kept.count > count {
            var best = (cost: Double.infinity, from: 0, to: 0)
            for from in kept { for to in kept where to != from && shares[to] >= shares[from] {
                let cost = shares[from] * Self.gap(places[from], places[to])
                if cost < best.cost { best = (cost, from, to) }
            } }
            guard best.from != best.to else { break }
            shares[best.to] += shares[best.from]
            kept.removeAll { $0 == best.from }
            home = home.map { $0 == best.from ? best.to : $0 }
        }
        kept.sort { (shares[$0], $1) > (shares[$1], $0) }
        colors = kept.map { PhotoColor(hex: file.hexes[$0], share: shares[$0] / whole) }
        points = []
        faces = file.faces.map { UInt8(kept.firstIndex(of: home[Int($0)]) ?? 0) }
    }

    /// How clearly each point belongs to each area, `colors.count` numbers per point. Borders run where two are equal.
    private var pull: [Float] = []

    /// Colors placed so that distance means "looks like another filament". Shade makes a color darker without making it another one,
    /// so clear colors are told apart by hue, and black, gray and white by lightness.
    static func place(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let byte = SIMD3<UInt8>(clamping: SIMD3<Int>(color.rounded(.toNearestOrAwayFromZero)))
        let (l, a, b) = ColorDistance.lab(red: byte.x, green: byte.y, blue: byte.z)
        func ramp(_ value: Double, _ low: Double, _ high: Double) -> Double {
            let share = max(0, min(1, (value - low) / (high - low)))
            return share * share * (3 - 2 * share)
        }
        // Strength relative to lightness stays the same in shade, so it tells dark red from black. Tuned on a real scan.
        let strength = hypot(a, b), tint = ramp(strength / (l + 16) * 70, 34, 58) * ramp(l, 4, 10)
        let turn = strength > 0 ? SIMD2(a, b) / strength : .zero
        return SIMD3(l * (0.8 - 0.55 * tint), turn.x * tint * 60, turn.y * tint * 60)
    }

    static func gap(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { ((a - b) * (a - b)).sum() }

    /// Takes a moment for a large model. Nil for a model without colors. `smallest` is the smallest area worth its own color, in square millimeters.
    public init?(of mesh: Mesh, count: Int, smallest: Float = 8) {
        let count = min(count, Self.most)
        guard var best = ColorAreas(of: mesh, looking: count, smallest: smallest, apart: 36) else { return nil }
        // Some colors are only thin rims where two others meet, and vanish. Then another color gets their place.
        for more in 1...4 where best.colors.count < count {
            guard let next = ColorAreas(of: mesh, looking: count + more, smallest: smallest, apart: 36), next.colors.count <= count else { break }
            if next.colors.count > best.colors.count { best = next }
        }
        self = best
    }

    private init?(of mesh: Mesh, looking count: Int, smallest: Float, apart: Double) {
        guard !mesh.triangles.isEmpty, mesh.colors.count == mesh.points.count, count > 0 else { return nil }
        let near = Neighbors(mesh), (soft, weight) = Self.spots(mesh, near), whole = weight.reduce(0, +)
        guard whole > 0 else { return nil }
        let places = soft.map(Self.place)
        let centers = Self.centers(places, weight, whole, count, apart: apart)

        // Gives each point its closest color, but lets its neighbors overrule a close call.
        var area = places.map { place in UInt8(centers.indices.min { Self.gap(centers[$0], place) < Self.gap(centers[$1], place) }!) }
        for _ in 0..<8 {
            var changed = false
            for point in area.indices where !near[point].isEmpty {
                var votes = [Double](repeating: 0, count: centers.count)
                for other in near[point] { votes[Int(area[Int(other)])] += 1 }
                let around = Double(near[point].count)
                var best = area[point], cost = Double.infinity
                for option in centers.indices where votes[option] > 0 || option == Int(area[point]) {
                    let total = min(900, Self.gap(centers[option], places[point])) + 260 * (1 - votes[option] / around)
                    if total < cost { cost = total; best = UInt8(option) }
                }
                if best != area[point] { area[point] = best; changed = true }
            }
            if !changed { break }
        }
        let least = max(Double(smallest), whole * 0.0003)
        Self.dropSpecks(&area, near, weight, smallest: least)
        let kinds = centers.count
        var share = Self.rounded(area, kinds, near)
        for point in area.indices { area[point] = UInt8((0..<kinds).max { share[point * kinds + $0] < share[point * kinds + $1] }!) }
        Self.dropSpecks(&area, near, weight, smallest: least)
        // Makes room for the areas that were given away again.
        for point in area.indices {
            let own = Int(area[point]), top = (0..<kinds).map { share[point * kinds + $0] }.max()!
            if share[point * kinds + own] < top { for kind in 0..<kinds { share[point * kinds + kind] = kind == own ? 1 : 0 } }
        }

        // The better lit part of an area shows its color. The rest is shade.
        var members = [[Int]](repeating: [], count: centers.count)
        for point in area.indices { members[Int(area[point])].append(point) }
        let named = members.enumerated().filter { !$0.element.isEmpty }.map { index, points -> (index: Int, color: PhotoColor) in
            let sorted = points.sorted { soft[$0].sum() < soft[$1].sum() }
            // Something black is brightest where it shines or meets another color, so there the middle counts.
            let usual = soft[sorted[sorted.count / 2]].max(), range = usual < 75 ? (30, 60) : (70, 95)
            let lit = sorted[(sorted.count * range.0 / 100)...max(sorted.count * range.0 / 100, sorted.count * range.1 / 100 - 1)]
            let mean = lit.reduce(SIMD3<Double>.zero) { $0 + soft[$1] } / Double(lit.count)
            return (index, PhotoColor(hex: String(format: "#%02X%02X%02X", Int(mean.x.rounded()), Int(mean.y.rounded()), Int(mean.z.rounded())),
                                      share: points.reduce(0) { $0 + weight[$1] } / whole))
        }.sorted { ($0.color.share, $1.index) > ($1.color.share, $0.index) }
        colors = named.map(\.color)
        var order = [UInt8](repeating: 0, count: centers.count)
        for (new, item) in named.enumerated() { order[item.index] = UInt8(new) }
        points = area.map { order[Int($0)] }
        pull = [Float](repeating: 0, count: area.count * named.count)
        for (new, item) in named.enumerated() { for point in area.indices { pull[point * named.count + new] = share[point * kinds + item.index] } }
    }

    /// Finds the colors that stand out, starting from the most common one, so a small but different spot such as an eye gets its turn.
    static func centers(_ places: [SIMD3<Double>], _ weight: [Double], _ whole: Double, _ count: Int, apart: Double) -> [SIMD3<Double>] {
        var bins: [SIMD3<Int>: (sum: SIMD3<Double>, weight: Double)] = [:]
        for (place, weight) in zip(places, weight) where weight > 0 {
            let key = SIMD3<Int>((place / 4).rounded(.down))
            let bin = bins[key] ?? (.zero, 0)
            bins[key] = (bin.sum + place * weight, bin.weight + weight)
        }
        // Sorted, so the same scan always gives the same answer.
        let spots = bins.sorted { ($0.key.x, $0.key.y, $0.key.z) < ($1.key.x, $1.key.y, $1.key.z) }.map { (place: $0.value.sum / $0.value.weight, weight: $0.value.weight / whole) }
        var centers = [spots.max { $0.weight < $1.weight }!.place]
        while centers.count < count {
            // How much of the surface is close to a spot, so a single odd point can't win.
            let next = spots.map { spot -> (SIMD3<Double>, Double) in
                let away = centers.map { gap($0, spot.place) }.min()!
                guard away > apart else { return (spot.place, 0) }
                let backing = spots.reduce(0) { gap($1.place, spot.place) < 50 ? $0 + $1.weight : $0 }
                return (spot.place, backing < 0.0008 ? 0 : away * backing.squareRoot().squareRoot())
            }.max { $0.1 < $1.1 }!
            guard next.1 > 0 else { break }
            centers.append(next.0)
            for _ in 0..<6 {
                var sums = [SIMD3<Double>](repeating: .zero, count: centers.count), totals = [Double](repeating: 0, count: centers.count)
                for spot in spots {
                    let nearest = centers.indices.min { gap(centers[$0], spot.place) < gap(centers[$1], spot.place) }!
                    // Far-off colors belong to no center yet, and must not drag one along.
                    let pull = spot.weight / (1 + gap(centers[nearest], spot.place) / 200)
                    sums[nearest] += spot.place * pull
                    totals[nearest] += pull
                }
                for index in centers.indices where totals[index] > 0 { centers[index] = sums[index] / totals[index] }
            }
        }
        return centers
    }

    /// Lets each point's area flow into its neighbors for a few steps, which turns ragged borders into smooth lines and closes thin rims.
    private static func rounded(_ area: [UInt8], _ kinds: Int, _ near: Neighbors) -> [Float] {
        var share = [Float](repeating: 0, count: area.count * kinds)
        for point in area.indices { share[point * kinds + Int(area[point])] = 1 }
        for _ in 0..<4 {
            let last = share
            for point in area.indices where !near[point].isEmpty {
                let part = 0.5 / Float(near[point].count)
                for kind in 0..<kinds {
                    var sum = last[point * kinds + kind] * 0.5
                    for other in near[point] { sum += last[Int(other) * kinds + kind] * part }
                    share[point * kinds + kind] = sum
                }
            }
        }
        return share
    }

    /// Gives islands too small to print well to the color around them.
    private static func dropSpecks(_ area: inout [UInt8], _ near: Neighbors, _ weight: [Double], smallest: Double) {
        for _ in 0..<3 {
            var seen = [Bool](repeating: false, count: area.count), changed = false
            for start in area.indices where !seen[start] {
                var island = [start], at = 0, total = 0.0
                var border: [UInt8: Int] = [:]
                seen[start] = true
                while at < island.count {
                    let point = island[at]
                    at += 1
                    total += weight[point]
                    for other in near[point] {
                        if area[Int(other)] != area[start] { border[area[Int(other)], default: 0] += 1 }
                        else if !seen[Int(other)] { seen[Int(other)] = true; island.append(Int(other)) }
                    }
                }
                guard total < smallest, let around = border.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { continue }
                for point in island { area[point] = around }
                changed = true
            }
            if !changed { return }
        }
    }

    /// The model with every triangle in one area. Triangles on a border are cut in two or more, so the border runs smoothly.
    /// The shape stays exactly the same. `mesh` must have the points this was made from.
    public func painted(_ mesh: Mesh) -> (mesh: Mesh, areas: [UInt8])? {
        if !faces.isEmpty { return mesh.triangles.count == faces.count ? (mesh, faces) : nil }
        guard mesh.points.count == points.count else { return nil }
        var result = Mesh(points: mesh.points, triangles: [], colors: mesh.colors), areas: [UInt8] = []
        result.triangles.reserveCapacity(mesh.triangles.count * 5 / 4)
        var cuts: [UInt64: UInt32] = [:]
        func middle(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let id = cuts[key] { return id }
            let id = UInt32(result.points.count)
            cuts[key] = id
            // Where the two areas are equally strong, but never so close to a corner that a sliver is left.
            let (from, to) = (Int(min(a, b)), Int(max(a, b))), kinds = colors.count, own = Int(points[from]), next = Int(points[to])
            let start = pull[from * kinds + own] - pull[from * kinds + next], end = pull[to * kinds + next] - pull[to * kinds + own]
            let place = start + end > 0 ? min(0.85, max(0.15, start / (start + end))) : 0.5
            result.points.append(mesh.points[from] * (1 - place) + mesh.points[to] * place)
            if !mesh.colors.isEmpty { result.colors.append(mesh.colors[Int(a)]) }
            return id
        }
        func add(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ area: UInt8) { result.triangles.append(SIMD3(a, b, c)); areas.append(area) }
        for t in mesh.triangles {
            let (x, y, z) = (points[Int(t.x)], points[Int(t.y)], points[Int(t.z)])
            if x == y, y == z { add(t.x, t.y, t.z, x); continue }
            if x != y, y != z, z != x {
                let a = middle(t.x, t.y), b = middle(t.y, t.z), c = middle(t.z, t.x), center = UInt32(result.points.count)
                result.points.append((mesh.points[Int(t.x)] + mesh.points[Int(t.y)] + mesh.points[Int(t.z)]) / 3)
                if !mesh.colors.isEmpty { result.colors.append(mesh.colors[Int(t.x)]) }
                add(t.x, a, center, x); add(a, t.y, center, y); add(t.y, b, center, y)
                add(b, t.z, center, z); add(t.z, c, center, z); add(c, t.x, center, x)
                continue
            }
            // The corner that differs from the other two, then the others in order.
            let turn = y == z ? 0 : z == x ? 1 : 2
            let tip = t[turn], left = t[(turn + 1) % 3], right = t[(turn + 2) % 3]
            let a = middle(tip, left), b = middle(right, tip)
            add(tip, a, b, points[Int(tip)])
            add(a, left, right, points[Int(left)])
            add(a, right, b, points[Int(left)])
        }
        return (result, areas)
    }

    /// A roll for each area. PLA comes first when there is some, because parts in different materials often don't stick together.
    /// A roll that is already loaded wins when it is a good match, unless that would mix materials.
    public func rolls(from filaments: [Filament], loaded: [Filament] = []) -> [(filament: Filament, isClose: Bool)] {
        let best = match(filaments + loaded), ready = match(loaded)
        guard ready.count == best.count else { return best }
        let mixed = zip(ready, best).map { $0.isClose ? $0 : $1 }
        return Set(mixed.map(\.filament.material)).count > 1 ? best : mixed
    }

    private func match(_ filaments: [Filament]) -> [(filament: Filament, isClose: Bool)] {
        guard !faces.isEmpty else { return Self.rolls(for: colors, from: filaments) }
        // A file says exactly which color it wants, so there is no light to allow for.
        let plain = filaments.filter { $0.hexes.count == 1 }, pla = plain.filter { $0.material == "PLA" }
        return colors.compactMap { color in
            (pla.isEmpty ? plain : pla).map { ($0, ColorDistance.between(color.hex, $0.hexes[0])) }.min { $0.1 < $1.1 }.map { ($0.0, $0.1 <= PhotoMatch.tolerance) }
        }
    }

    static func rolls(for colors: [PhotoColor], from filaments: [Filament]) -> [(filament: Filament, isClose: Bool)] {
        let plain = filaments.filter { $0.hexes.count == 1 }, pla = plain.filter { $0.material == "PLA" }
        let usable = pla.isEmpty ? plain : pla
        return colors.compactMap { color in
            usable.map { ($0, Self.distance(color.hex, to: $0)) }.min { $0.1 < $1.1 }.map { ($0.0, $0.1 <= PhotoMatch.tolerance) }
        }
    }

    /// How far a roll is from a scanned color. Rooms are darker than daylight, so a roll that is the same color in better light counts as close.
    private static func distance(_ scanned: String, to roll: Filament) -> Double {
        let value = Int(scanned.dropFirst(), radix: 16) ?? 0, parts = [value >> 16 & 255, value >> 8 & 255, value & 255].map(Double.init)
        // Black filament picks up the color of the light around it.
        if let most = parts.max(), most < 75, ColorDistance.between("#000000", roll.hexes[0]) < 14 { return 2 + most / 10 }
        // White and cream take on the warm tone of lamps, so a weak tint may be the light and not the filament.
        let (l, a, b) = ColorDistance.lab(scanned), gray = parts.reduce(0, +) / 3
        let fades = hypot(a, b) / (l + 16) * 70 < 34 && l > 25 ? [0, 0.5, 0.75] : [0]
        return fades.flatMap { fade in
            [1, 1.15, 1.3, 1.5].map { light -> Double in
                let lit = parts.map { min(255, Int((($0 + (gray - $0) * fade) * light).rounded())) }
                return ColorDistance.between(String(format: "#%02X%02X%02X", lit[0], lit[1], lit[2]), roll.hexes[0]) + (light - 1) * 10 + fade * 6
            }
        }.min()!
    }

    /// The closest filament to buy for each area. Nil where nothing for sale is closer than `filaments`.
    public func better(than filaments: [Filament], catalog: ColorCatalog = .bambu) -> [Filament?] {
        zip(colors, rolls(from: filaments)).map { color, roll in
            guard !roll.isClose else { return nil }
            let now = Self.distance(color.hex, to: roll.filament)
            let best = Ideas.choices(catalog).map { ($0, Self.distance(color.hex, to: $0)) }.min { $0.1 < $1.1 }
            return best.flatMap { $0.1 < now - 4 ? $0.0 : nil }
        }
    }

    /// How many colors to start with: as many as clearly differ. Shades of one color count once.
    public static func suggestedCount(for mesh: Mesh) -> Int {
        guard let all = ColorAreas(of: mesh, looking: 8, smallest: 8, apart: 300) else { return 1 }
        var different: [SIMD3<Double>] = []
        for color in all.colors where color.share >= 0.002 {
            let value = Int(color.hex.dropFirst(), radix: 16) ?? 0
            let place = Self.place(SIMD3(Double(value >> 16 & 255), Double(value >> 8 & 255), Double(value & 255)))
            guard different.allSatisfy({ Self.gap($0, place) > 550 }) else { continue }
            // A little of a color halfway between two others is where those two blur into each other.
            let isBlur = color.share < 0.02 && different.indices.contains { first in
                different.indices.contains { second in
                    let along = different[second] - different[first], length = (along * along).sum()
                    let share = length > 0 ? ((place - different[first]) * along).sum() / length : 0
                    return share > 0.1 && share < 0.9 && Self.gap(different[first] + along * share, place) < 200
                }
            }
            if !isBlur { different.append(place) }
        }
        return max(1, different.count)
    }

    /// The connected patch around a triangle of a painted model gets another area's color. Returns false when there is nothing to change.
    /// `mesh` must be the model this was made from, and `corners` a triangle of what `painted` returned.
    public mutating func repaint(patchAt corners: SIMD3<UInt32>, painted area: UInt8, as next: UInt8, on mesh: Mesh) -> Bool {
        if !faces.isEmpty { return repaintFaces(corners, area, next, mesh) }
        guard area != next, Int(next) < colors.count, mesh.points.count == points.count,
              let start = (0..<3).map({ Int(corners[$0]) }).first(where: { $0 < points.count && points[$0] == area }) else { return false }
        let near = Neighbors(mesh), kinds = colors.count
        var queue = [start]
        points[start] = next
        while let point = queue.popLast() {
            for kind in 0..<kinds { pull[point * kinds + kind] = kind == Int(next) ? 1 : 0 }
            for other in near[point] where points[Int(other)] == area { points[Int(other)] = next; queue.append(Int(other)) }
        }
        var shares = [Double](repeating: 0, count: kinds)
        for t in mesh.triangles {
            let third = Double(mesh.area(of: t)) / 3
            for corner in 0..<3 { shares[Int(points[Int(t[corner])])] += third }
        }
        let whole = shares.reduce(0, +)
        for kind in 0..<kinds { colors[kind].share = shares[kind] / whole }
        return true
    }

    /// Follows shared edges to every triangle of the patch.
    private mutating func repaintFaces(_ corners: SIMD3<UInt32>, _ area: UInt8, _ next: UInt8, _ mesh: Mesh) -> Bool {
        guard area != next, Int(next) < colors.count, faces.count == mesh.triangles.count,
              let start = mesh.triangles.firstIndex(of: corners), faces[start] == area else { return false }
        var around = [Int32](repeating: 0, count: mesh.points.count + 1)
        for t in mesh.triangles { for corner in 0..<3 { around[Int(t[corner]) + 1] += 1 } }
        for at in 1..<around.count { around[at] += around[at - 1] }
        var fill = around, list = [Int32](repeating: 0, count: mesh.triangles.count * 3)
        for (index, t) in mesh.triangles.enumerated() { for corner in 0..<3 { list[Int(fill[Int(t[corner])])] = Int32(index); fill[Int(t[corner])] += 1 } }
        var queue = [start]
        faces[start] = next
        while let index = queue.popLast() {
            let t = mesh.triangles[index]
            for corner in 0..<3 {
                let a = t[corner], b = t[(corner + 1) % 3]
                for other in list[Int(around[Int(a)])..<Int(around[Int(a) + 1])].map(Int.init) where faces[other] == area {
                    let o = mesh.triangles[other]
                    if o.x == b || o.y == b || o.z == b { faces[other] = next; queue.append(other) }
                }
            }
        }
        var shares = [Double](repeating: 0, count: colors.count)
        for (face, t) in zip(faces, mesh.triangles) { shares[Int(face)] += Double(mesh.area(of: t)) }
        let whole = shares.reduce(0, +)
        for kind in colors.indices { colors[kind].share = shares[kind] / whole }
        return true
    }

    /// Evened-out colors, and how much of the surface each point stands for.
    private static func spots(_ mesh: Mesh, _ near: Neighbors) -> (colors: [SIMD3<Double>], weight: [Double]) {
        // Each point stands for a third of the triangles around it.
        var weight = [Double](repeating: 0, count: mesh.points.count)
        for t in mesh.triangles {
            let third = Double(mesh.area(of: t)) / 3
            for corner in 0..<3 { weight[Int(t[corner])] += third }
        }
        // Evens out specks before looking for colors.
        var soft = mesh.colors.map { SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z)) }
        for _ in 0..<2 {
            let last = soft
            for point in soft.indices {
                var sum = last[point] * 2, parts = 2.0
                for other in near[point] { sum += last[Int(other)]; parts += 1 }
                soft[point] = sum / parts
            }
        }
        return (soft, weight)
    }
}

/// What printing in several colors costs. Each swap flushes out the old color.
public struct SwapCost: Equatable, Sendable {
    public var swaps: Int
    /// Measured by slicing a scan for the P1S in Bambu Studio 2.9 with one to five PLA colors.
    /// Going from a dark color to a light one flushes more, from 0.33 to 0.48 grams a swap in those tests.
    public var hours: Double { Double(swaps) * 105 / 3600 }
    public var grams: Double { Double(swaps) * 0.42 }

    /// Counts the colors on every layer. One color fewer than that is swapped in, because a layer can start with the color the last one ended with.
    public init(_ parts: [ModelPart], layer: Float = 0.2) {
        let height = parts.compactMap { $0.mesh.bounds?.high.z }.max() ?? 0, count = max(0, Int((height / layer).rounded(.up)))
        var rolls: [Paint.Roll] = [], layers = [UInt32](repeating: 0, count: count)
        for part in parts {
            let bits = (part.paint?.rolls ?? part.rolls).map { roll -> UInt32 in
                if !rolls.contains(roll) { rolls.append(roll) }
                return 1 << UInt32(min(31, rolls.firstIndex(of: roll)!))
            }
            for (at, t) in part.mesh.triangles.enumerated() {
                let heights = [part.mesh.points[Int(t.x)].z, part.mesh.points[Int(t.y)].z, part.mesh.points[Int(t.z)].z]
                // A layer is cut through its middle.
                let first = max(0, Int((heights.min()! / layer - 0.5).rounded(.up))), last = min(count - 1, Int((heights.max()! / layer - 0.5).rounded(.down)))
                guard first <= last else { continue }
                let bit = bits[part.paint.map { Int($0.areas[at]) } ?? 0]
                for level in first...last { layers[level] |= bit }
            }
        }
        swaps = layers.reduce(0) { $0 + max(0, $1.nonzeroBitCount - 1) }
    }
}

/// The points that share an edge with each point, in one flat list.
private struct Neighbors {
    private var start: [Int32], list: [UInt32]

    init(_ mesh: Mesh) {
        var counts = [Int32](repeating: 0, count: mesh.points.count + 1)
        for t in mesh.triangles { for corner in 0..<3 { counts[Int(t[corner]) + 1] += 1 } }
        for at in 1..<counts.count { counts[at] += counts[at - 1] }
        start = counts
        // On a closed surface, taking the next corner of each triangle lists every neighbor once.
        list = [UInt32](repeating: 0, count: Int(counts.last!))
        var fill = counts
        for t in mesh.triangles {
            for corner in 0..<3 {
                let point = Int(t[corner])
                list[Int(fill[point])] = t[(corner + 1) % 3]
                fill[point] += 1
            }
        }
    }

    subscript(_ point: Int) -> ArraySlice<UInt32> { list[Int(start[point])..<Int(start[point + 1])] }
}

extension Mesh {
    func area(of t: SIMD3<UInt32>) -> Float {
        let a = points[Int(t.x)], u = points[Int(t.y)] - a, v = points[Int(t.z)] - a
        let normal = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
        return (normal * normal).sum().squareRoot() / 2
    }
}
