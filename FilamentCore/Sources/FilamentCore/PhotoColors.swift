import Foundation

/// A color that covers a good part of an object in a photo.
public struct PhotoColor: Hashable, Sendable {
    public var hex: String
    /// Share of the object, from 0 to 1.
    public var share: Double

    public init(hex: String, share: Double) {
        self.hex = hex
        self.share = share
    }
}

/// What a photo shows of a model's colors.
public struct PhotoLook: Hashable, Sendable {
    public var colors: [PhotoColor]
    /// Drawn by the site from the model file, always in the same blue, so the color says nothing about the model.
    public var isPreview: Bool

    public init(colors: [PhotoColor], isPreview: Bool = false) {
        self.colors = colors
        self.isPreview = isPreview
    }
}

/// Guesses the main colors of the object in a photo. Light, painted models and busy backgrounds can fool it.
public enum PhotoColors {
    private struct Pixel {
        var red, green, blue: UInt8
        var l, a, b: Double

        /// Shade darkens a color but barely moves `a` and `b` relative to lightness, so a shaded side still counts as the same color.
        func distance(_ other: Pixel) -> Double {
            let da = a / (l + 16) - other.a / (other.l + 16), db = b / (l + 16) - other.b / (other.l + 16)
            // Tint is unreliable in deep shade.
            let trust = max(0.3, min(1, min(l, other.l) / 35))
            return hypot(hypot(da, db) * 70 * trust, (l - other.l) * 0.25)
        }

        var strength: Double { hypot(a, b) }

        /// The same filament in other light: about the same hue, and not much lighter or darker.
        func isShade(of other: Pixel) -> Bool {
            guard strength > 9, other.strength > 9, abs(l - other.l) < 28 else { return false }
            var turn = abs(atan2(b, a) - atan2(other.b, other.a))
            if turn > .pi { turn = 2 * .pi - turn }
            return turn < 0.35
        }

        func plainDistance(_ other: Pixel) -> Double { hypot(hypot(a - other.a, b - other.b), l - other.l) }
    }

    /// Reads a small image, about 64 pixels across, given as red, green, blue and one unused byte per pixel.
    public static func main(in bytes: [UInt8], width: Int, height: Int) -> [PhotoColor] { look(in: bytes, width: width, height: height).colors }

    public static func look(in bytes: [UInt8], width: Int, height: Int) -> PhotoLook {
        guard width > 8, height > 8, bytes.count >= width * height * 4 else { return PhotoLook(colors: []) }
        let pixels = (0..<width * height).map { index -> Pixel in
            let red = bytes[index * 4], green = bytes[index * 4 + 1], blue = bytes[index * 4 + 2]
            let (l, a, b) = ColorDistance.lab(red: red, green: green, blue: blue)
            return Pixel(red: red, green: green, blue: blue, l: l, a: a, b: b)
        }
        let behind = background(pixels, width, height)
        // When almost everything looks like background, the object fills the frame or matches what is behind it.
        let useAll = behind.filter { !$0 }.count < pixels.count / 25

        // The middle of the photo counts most.
        var samples: [(pixel: Pixel, weight: Double)] = []
        for y in 0..<height {
            for x in 0..<width where useAll || !behind[y * width + x] {
                let across = Double(x) / Double(width - 1) * 2 - 1, down = Double(y) / Double(height - 1) * 2 - 1
                samples.append((pixels[y * width + x], exp(-2 * (across * across + down * down))))
            }
        }

        // Gray in front of a gray wall or floor is most likely more of that floor, when the object has a color.
        let edge = pixels.indices.filter { $0 % width == 0 || $0 % width == width - 1 || $0 < width || $0 >= width * (height - 1) }.map { pixels[$0] }
        let grays = edge.filter { $0.strength < 8 }
        var groups = main(of: samples, joiningShades: true)
        let plainEdge = grays.count * 10 >= edge.count * 9
        if plainEdge, let low = grays.map(\.l).min(), let high = grays.map(\.l).max() {
            let colored = groups.filter { $0.color.strength >= 15 }
            if colored.reduce(0, { $0 + $1.weight }) >= 0.3 { groups.removeAll { $0.color.strength < 10 && $0.color.l > low - 6 && $0.color.l < high + 4 } }
        }
        let colors = named(groups)
        var isPreview = false
        if plainEdge, groups.count == 1, let only = groups.first?.color, only.strength > 28 {
            let hue = atan2(only.b, only.a) * 180 / .pi, light = grays.reduce(0) { $0 + $1.l } / Double(grays.count)
            isPreview = hue > -90 && hue < -62 && light > 50 && light < 90 && !isEven(grays)
        }
        return PhotoLook(colors: colors, isPreview: isPreview)
    }

    /// One flat tone, such as a white page. The site's own pictures have a floor and a wall in several grays.
    private static func isEven(_ grays: [Pixel]) -> Bool {
        let sorted = grays.map(\.l).sorted()
        return sorted[sorted.count * 9 / 10] - sorted[sorted.count / 10] < 2
    }

    /// The main colors of a scanned model.
    public static func main(of mesh: Mesh) -> [PhotoColor] {
        let step = max(1, mesh.colors.count / 4000)
        return named(main(of: stride(from: 0, to: mesh.colors.count, by: step).map { at in
            let color = mesh.colors[at], (l, a, b) = ColorDistance.lab(red: color.x, green: color.y, blue: color.z)
            return (Pixel(red: color.x, green: color.y, blue: color.z, l: l, a: a, b: b), 1)
        }, joiningShades: false))
    }

    private typealias Group = (color: Pixel, weight: Double)

    private static func named(_ groups: [Group]) -> [PhotoColor] {
        let whole = groups.reduce(0) { $0 + $1.weight }
        return groups.map { PhotoColor(hex: String(format: "#%02X%02X%02X", Int($0.color.red), Int($0.color.green), Int($0.color.blue)), share: $0.weight / whole) }
    }

    /// Largest first, with weights that are shares of everything.
    private static func main(of samples: [(pixel: Pixel, weight: Double)], joiningShades: Bool) -> [Group] {
        var groups = grouped(samples).sorted { $0.weight > $1.weight }
        if joiningShades {
            var joined: [Group] = []
            for group in groups {
                if let at = joined.firstIndex(where: { group.color.isShade(of: $0.color) }) { joined[at].weight += group.weight } else { joined.append(group) }
            }
            groups = joined
        }
        let total = groups.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return [] }
        let kept = groups.filter { group in
            let share = group.weight / total
            // A little near-black is usually shadow.
            let shadow = group.color.l < 22 && hypot(group.color.a, group.color.b) < 12
            return share >= (shadow ? 0.2 : 0.1)
        }.sorted { $0.weight > $1.weight }.prefix(4)
        return kept.map { ($0.color, $0.weight / total) }
    }

    /// Marks what is connected to the edge of the photo and looks like most of that edge.
    private static func background(_ pixels: [Pixel], _ width: Int, _ height: Int) -> [Bool] {
        let edge = pixels.indices.filter { $0 % width == 0 || $0 % width == width - 1 || $0 < width || $0 >= width * (height - 1) }
        var looks: [(pixel: Pixel, count: Int)] = []
        for index in edge {
            if let match = looks.firstIndex(where: { $0.pixel.plainDistance(pixels[index]) < 12 }) { looks[match].count += 1 }
            else { looks.append((pixels[index], 1)) }
        }
        let common = looks.filter { $0.count * 100 >= edge.count * 12 }.map(\.pixel)
        var marked = [Bool](repeating: false, count: pixels.count)
        var queue = edge.filter { index in common.contains { $0.plainDistance(pixels[index]) < 14 } }
        for index in queue { marked[index] = true }
        while let index = queue.popLast() {
            let x = index % width, y = index / width
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && nx < width && ny >= 0 && ny < height {
                let next = ny * width + nx
                guard !marked[next] else { continue }
                let nearest = common.map { $0.plainDistance(pixels[next]) }.min() ?? .infinity
                // The second case follows a soft shadow or a gradient.
                if nearest < 14 || nearest < 28 && pixels[index].plainDistance(pixels[next]) < 4 {
                    marked[next] = true
                    queue.append(next)
                }
            }
        }
        return marked
    }

    private static func grouped(_ samples: [(pixel: Pixel, weight: Double)]) -> [(color: Pixel, weight: Double)] {
        let near = 14.0
        // Start from the most common colors, so the result doesn't depend on where in the photo they are.
        var bins: [Int: (color: Pixel, weight: Double, most: Double)] = [:]
        for (pixel, weight) in samples {
            let key = Int(pixel.red) / 24 * 121 + Int(pixel.green) / 24 * 11 + Int(pixel.blue) / 24
            let bin = bins[key] ?? (pixel, 0, 0)
            bins[key] = (weight > bin.most ? pixel : bin.color, bin.weight + weight, max(weight, bin.most))
        }
        var centers: [Pixel] = []
        for bin in bins.sorted(by: { ($0.value.weight, $0.key) > ($1.value.weight, $1.key) }).map(\.value.color) where !centers.contains(where: { $0.distance(bin) < near }) {
            centers.append(bin)
        }
        var members = [[(pixel: Pixel, weight: Double)]](repeating: [], count: centers.count)
        for sample in samples {
            let nearest = centers.indices.min { centers[$0].distance(sample.pixel) < centers[$1].distance(sample.pixel) }!
            members[nearest].append(sample)
        }
        return members.filter { !$0.isEmpty }.map { group in
            // The best lit part shows the filament's color. The rest is shade.
            let lit = group.sorted { $0.pixel.l > $1.pixel.l }.prefix(max(1, group.count / 4))
            let weight = lit.reduce(0) { $0 + $1.weight }
            func mean(_ part: KeyPath<Pixel, UInt8>) -> UInt8 { UInt8(lit.reduce(0) { $0 + Double($1.pixel[keyPath: part]) * $1.weight } / weight) }
            let red = mean(\.red), green = mean(\.green), blue = mean(\.blue)
            let (l, a, b) = ColorDistance.lab(red: red, green: green, blue: blue)
            return (Pixel(red: red, green: green, blue: blue, l: l, a: a, b: b), group.reduce(0) { $0 + $1.weight })
        }
    }
}

/// How the colors in a photo compare with a set of rolls.
public struct PhotoMatch: Hashable, Sendable {
    public enum Fit: Int, Sendable, CaseIterable { case yours, anyColor, oneShort, other }

    public struct Pair: Hashable, Sendable {
        public var color: PhotoColor
        /// The closest roll, even when it isn't close.
        public var filament: Filament
        public var distance: Double
        public var isClose: Bool { distance <= PhotoMatch.tolerance }
    }

    /// Photos vary with light, so this is looser than comparing two spools.
    static let tolerance = 16.0

    public var pairs: [Pair]
    public var fit: Fit
    /// The roll to use for a model of one color, which can be printed in any.
    public var suggestion: Filament?

    /// `filaments` has the rolls to use up first in front.
    public init(look: PhotoLook, filaments: [Filament]) {
        let usable = filaments.filter { $0.hexes.count == 1 }
        pairs = look.colors.compactMap { color in
            usable.map { Pair(color: color, filament: $0, distance: ColorDistance.between($0.hexes[0], color.hex)) }.min { $0.distance < $1.distance }
        }
        let missing = pairs.filter { !$0.isClose }.count
        if pairs.count == 1 {
            fit = .anyColor
            // The color of a preview means nothing, so then any roll is as good.
            suggestion = look.isPreview || missing == 1 ? usable.first : pairs[0].filament
        } else { fit = pairs.isEmpty ? .other : missing == 0 ? .yours : missing == 1 ? .oneShort : .other }
    }

    public init(colors: [PhotoColor], filaments: [Filament]) { self.init(look: PhotoLook(colors: colors), filaments: filaments) }

    /// The one color that isn't on the shelf, as the closest filament that can be bought.
    public func wanted(catalog: ColorCatalog = .bambu) -> Filament? {
        guard fit == .oneShort, let missing = pairs.first(where: { !$0.isClose }) else { return nil }
        let best = Ideas.choices(catalog).map { ($0, ColorDistance.between($0.hexes[0], missing.color.hex)) }.min { $0.1 < $1.1 }
        return best.flatMap { $0.1 <= Self.tolerance ? $0.0 : nil }
    }

    /// Lower is closer. Colors that cover more of the object count more.
    public var difference: Double { pairs.reduce(0) { $0 + $1.distance * $1.color.share } }
}

/// Which missing colors came up in searches. It holds the person's own words and counts, and nothing from the site.
public struct SearchHistory: Codable, Equatable, Sendable {
    /// For each search, how many models lacked only this filament.
    private var searches: [String: [String: Int]] = [:]
    /// Oldest first.
    private var order: [String] = []

    public init() {}
    public var isEmpty: Bool { searches.isEmpty }

    /// Replaces what the same search found before, so repeating it doesn't count twice.
    public mutating func record(_ words: String, wanted: [Filament]) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !words.isEmpty else { return }
        order.removeAll { $0 == words }
        order.append(words)
        searches[words] = Dictionary(wanted.map { ($0.key, 1) }, uniquingKeysWith: +)
        while order.count > 100 { searches[order.removeFirst()] = nil }
    }

    public struct Wish: Identifiable, Sendable {
        public var filament: Filament
        public var models: Int
        /// The searches it came up in, most models first.
        public var searches: [String]
        public var id: String { filament.key }
    }

    /// The filaments that would complete the most models, without ones that look like something on the shelf.
    public func wishes(shelf: [Filament], catalog: ColorCatalog = .bambu, limit: Int = 5) -> [Wish] {
        let owned = shelf.filter { $0.hexes.count == 1 }
        return Ideas.choices(catalog).compactMap { choice -> Wish? in
            let hits = order.compactMap { words in searches[words]?[choice.key].map { (words, $0) } }.sorted { $0.1 > $1.1 }
            guard !hits.isEmpty, !owned.contains(where: { ColorDistance.between($0.hexes[0], choice.hexes[0]) < 5 }) else { return nil }
            return Wish(filament: choice, models: hits.reduce(0) { $0 + $1.1 }, searches: hits.map(\.0))
        }
        .sorted { ($0.models, $1.filament.color) > ($1.models, $0.filament.color) }
        .prefix(limit).map { $0 }
    }
}
