import Foundation

/// Bambu Lab's published color codes.
public struct ColorCatalog: Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        public let code: String
        public let line: String
        public let name: String
        public let hexes: [String]

        public var filament: Filament {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            return Filament(brand: "Bambu Lab", material: parts[0], finish: parts.count > 1 ? parts[1] : "", color: name, code: code, hexes: hexes)
        }
    }

    public let entries: [Entry]
    private let byCode: [String: Entry]

    public static let bambu: ColorCatalog = {
        guard let url = Bundle.module.url(forResource: "bambu-colors", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { preconditionFailure("bambu-colors.json is missing from the build") }
        return ColorCatalog(entries: entries)
    }()

    public init(entries: [Entry]) {
        self.entries = entries
        byCode = Dictionary(entries.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func entry(code: String) -> Entry? { byCode[code] }

    /// Approximate colors for brands that publish no codes, for drawing the roll only.
    public static func approximateHexes(for color: String) -> [String] {
        let parts = color.components(separatedBy: "/")
        return parts.compactMap { part in
            let words = Filament.normalized(part).split(separator: " ").map(String.init)
            return words.reversed().lazy.compactMap { basicHexes[$0] }.first
        }
    }

    static let basicHexes: [String: String] = [
        "black": "#1C1C1C", "white": "#F6F6F4", "gray": "#8E9089", "grey": "#8E9089", "silver": "#A6A9AA",
        "red": "#C12E1F", "orange": "#F47A20", "yellow": "#F4D92A", "green": "#3FA34D", "blue": "#2D6FC4",
        "purple": "#6A45B5", "violet": "#5B3A8E", "pink": "#F2A0B8", "magenta": "#D6217F", "fuchsia": "#C6338F",
        "cyan": "#0098D6", "teal": "#1C8C96", "turquoise": "#00A8AE", "brown": "#7A4B32", "beige": "#EADCC8",
        "gold": "#C99A3B", "bronze": "#847D48", "copper": "#A8603A", "ivory": "#F3ECD9", "tan": "#D2B48C",
        "walnut": "#6A4A33", "cherry": "#8F4B32", "bamboo": "#D2B07C", "ebony": "#3A2F2A", "oak": "#C2A172",
        "clear": "#DDE6E8", "transparent": "#DDE6E8", "natural": "#E8E2D2",
    ]
}
