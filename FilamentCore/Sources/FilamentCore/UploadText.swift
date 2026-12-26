import Foundation

/// Text for the form that MakerWorld shows when a person uploads a model of their own. The person pastes it in and can change it.
public struct UploadText: Hashable, Sendable {
    public var title: String
    public var description: String
    public var tags: [String]
    /// A kind of thing to look for in the site's list of categories. Nil when the name doesn't tell.
    public var category: String?

    /// `size` is in millimeters. `about` is what the person says about it.
    public init(name: String, size: SIMD3<Float>, colors: [String], isScan: Bool, text: String = "", about: String = "", printer: String? = nil) {
        let clean = name.replacingOccurrences(of: "_", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = clean.isEmpty ? "My model" : clean.prefix(1).uppercased() + clean.dropFirst()

        var lines: [String] = []
        let about = about.trimmingCharacters(in: .whitespacesAndNewlines)
        if !about.isEmpty { lines.append(about) }
        if isScan { lines.append("Scanned from a real object with an iPhone, so small details may be a little soft.") }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { lines.append("With raised text: “\(words)”.") }
        lines.append("Size: \(Self.millimeters(size.x)) x \(Self.millimeters(size.y)) x \(Self.millimeters(size.z)) mm (width, depth, height).")
        var seen = Set<String>()
        let colors = colors.filter { !$0.isEmpty && seen.insert($0).inserted }
        if colors.count == 1 { lines.append("Color: \(colors[0]).") }
        if colors.count > 1 { lines.append("Colors: \(colors.joined(separator: ", ")).") }
        if let printer { lines.append("Set up for a Bambu Lab \(printer).") }
        description = lines.joined(separator: "\n\n")

        let small: Set<String> = ["a", "an", "and", "for", "from", "in", "my", "of", "on", "the", "to", "with", "scan", "model", "final", "copy"]
        let named = title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 && !small.contains($0) && Int($0) == nil }
        var tags: [String] = []
        for tag in named.prefix(5) + (isScan ? ["3d scan"] : []) + (colors.count > 1 ? ["multicolor"] : []) where !tags.contains(tag) { tags.append(tag) }
        self.tags = tags
        category = Self.kinds.first { kind in named.contains { word in kind.words.contains { word == $0 || word == $0 + "s" } } }?.name
    }

    private static func millimeters(_ value: Float) -> String { value.isFinite ? "\(Int(max(0, min(value, 99_999)).rounded()))" : "0" }

    private static let kinds: [(name: String, words: [String])] = [
        ("Household", ["shaker", "vase", "bowl", "cup", "mug", "bottle", "planter", "pot", "lamp", "coaster", "tray", "box", "hook", "holder", "stand"]),
        ("Toys and games", ["toy", "figure", "game", "dice", "puzzle", "dragon", "dinosaur", "dino", "car", "robot", "animal", "cat", "dog", "bear"]),
        ("Tools", ["tool", "wrench", "clamp", "jig", "bracket", "mount", "adapter"]),
        ("Art", ["statue", "bust", "sculpture", "sign", "relief", "ornament"]),
        ("Fashion", ["ring", "earring", "bracelet", "necklace", "keychain", "badge", "pin"]),
    ]
}

