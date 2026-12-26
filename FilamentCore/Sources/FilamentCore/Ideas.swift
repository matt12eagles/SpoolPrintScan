import Foundation

/// A kind of project and the colors it needs. The app suggests what to look for, not a particular model.
public struct Idea: Identifiable, Hashable, Sendable {
    public struct Need: Hashable, Sendable {
        public var name: String
        public var hex: String
        /// How far a filament's color may be from `hex` and still do.
        public var tolerance: Double
        /// Set when only one Bambu Lab color works, as when colors are mixed.
        public var code: String?

        /// How far off a filament is, or nil when it won't do.
        func distance(to filament: Filament) -> Double? {
            guard filament.hexes.count == 1 else { return nil }
            if let code { return filament.code == code ? 0 : nil }
            let distance = ColorDistance.between(filament.hexes[0], hex)
            return distance <= tolerance ? distance : nil
        }
    }

    public var name: String
    public var note: String
    public var search: String
    public var needs: [Need]
    public var id: String { name }
}

public struct IdeaMatch: Identifiable, Sendable {
    public var idea: Idea
    /// The roll to use for each color the shelf covers.
    public var have: [(need: Idea.Need, filament: Filament)]
    public var missing: [Idea.Need]
    public var id: String { idea.id }
}

public struct BuySuggestion: Identifiable, Sendable {
    public var filament: Filament
    /// Ideas that need only this color to be complete.
    public var completes: [Idea]
    /// The closest color on the shelf, when nothing there looks like this one.
    public var closest: Filament?
    public var id: String { filament.key }
}

public enum Ideas {
    private static let palette: [String: (hex: String, tolerance: Double)] = [
        "Black": ("#101010", 14), "White": ("#FFFFFF", 9), "Gray": ("#8E9089", 13), "Red": ("#C12E1F", 13), "Orange": ("#FF6A13", 14),
        "Yellow": ("#F4EE2A", 13), "Green": ("#2F9A3F", 17), "Dark green": ("#2F5D3A", 15), "Blue": ("#0A3FA0", 16), "Light blue": ("#7FC4DE", 14),
        "Purple": ("#5E43B7", 15), "Pink": ("#F2A0B8", 13), "Brown": ("#7A4B32", 14), "Tan": ("#D9BE97", 11), "Gold": ("#D5A021", 13),
        "Terracotta": ("#B15533", 11), "Turquoise": ("#00B1B7", 12),
    ]

    private static func idea(_ name: String, _ note: String, _ search: String, _ colors: String...) -> Idea {
        Idea(name: name, note: note, search: search, needs: colors.map { Idea.Need(name: $0, hex: palette[$0]!.hex, tolerance: palette[$0]!.tolerance) })
    }

    public static let all: [Idea] = [
        Idea(name: "Full-color photo lithophane", note: "Four PLA Basic colors mix to print a photo that shows when light shines through.", search: "cmyk lithophane", needs: [("Cyan", "#0086D6", "10603"), ("Magenta", "#EC008C", "10202"), ("Yellow", "#F4EE2A", "10400"), ("Jade White", "#FFFFFF", "10100")].map { Idea.Need(name: $0.0, hex: $0.1, tolerance: 0, code: $0.2) }),
        idea("Potted succulent", "A plant that never needs water, in a clay-colored pot.", "succulent planter", "Green", "Terracotta"),
        idea("Mountain landscape", "Layers of color stacked into a wall picture.", "layered mountain landscape", "Dark green", "Light blue", "White", "Gray"),
        idea("Sunset layered art", "Warm bands behind a dark skyline.", "sunset layered wall art", "Orange", "Yellow", "Pink", "Black"),
        idea("Jointed dragon", "Prints in one piece and moves straight off the plate.", "articulated dragon", "Red", "Gold"),
        idea("Ocean dragon", "A jointed toy in sea colors.", "articulated sea dragon", "Turquoise", "Blue"),
        idea("Mushroom lamp", "A red cap with a white stem that lets light through.", "mushroom lamp", "Red", "White"),
        idea("Bumblebee", "A small desk figure with stripes.", "bumblebee", "Yellow", "Black", "White"),
        idea("Honeycomb shelf", "Six-sided shelves that join together.", "honeycomb shelf", "Gold", "Black"),
        idea("Chess set", "Two sets of pieces in opposite colors.", "chess set", "Black", "White"),
        idea("Wooden-look chess set", "Warm light and dark pieces.", "chess set wood", "Brown", "Tan"),
        idea("Retro robot", "Gray body, bright buttons.", "retro robot", "Gray", "Red", "Yellow"),
        idea("Space rocket", "A toy rocket with a red nose.", "toy rocket", "White", "Red", "Gray"),
        idea("Panda", "A two-color figure or phone stand.", "panda", "Black", "White"),
        idea("Penguin", "Three colors, and small enough for scraps.", "penguin", "Black", "White", "Orange"),
        idea("Fox", "An orange fox with a white tail tip.", "fox", "Orange", "White", "Black"),
        idea("Frog", "A cheerful frog for a plant pot.", "frog", "Green", "White", "Black"),
        idea("Axolotl", "A pink figure that moves.", "articulated axolotl", "Pink", "White"),
        idea("Octopus", "Jointed arms and a soft-looking head.", "articulated octopus", "Purple", "Pink"),
        idea("Vase of roses", "Red flowers on green stems.", "rose bouquet", "Red", "Dark green"),
        idea("Sunflower", "Yellow petals around a dark center.", "sunflower", "Yellow", "Brown", "Green"),
        idea("Lavender bunch", "Purple flowers that never drop.", "lavender flower", "Purple", "Green"),
        idea("Cactus pen holder", "Pens stand in for spines.", "cactus pen holder", "Dark green", "Terracotta", "Pink"),
        idea("Treasure chest", "A box with metal-look bands.", "treasure chest", "Brown", "Gold"),
        idea("Crown", "Gold with red stones, for dressing up.", "crown", "Gold", "Red"),
        idea("Ocean wave tray", "A tray with foam along the edge.", "wave tray", "Blue", "Light blue", "White"),
        idea("Beach coasters", "Sand meeting the water.", "beach coaster", "Tan", "Turquoise", "White"),
        idea("Name sign", "Raised letters on a plain background.", "name sign", "White", "Black"),
        idea("Desk organizer", "Drawers in two calm colors.", "desk organizer drawers", "Gray", "White"),
        idea("Traffic light", "A toy or a working lamp.", "traffic light", "Red", "Yellow", "Green", "Black"),
        idea("Rainbow", "Six bands for a shelf or a door.", "rainbow", "Red", "Orange", "Yellow", "Green", "Blue", "Purple"),
        idea("Snowflake ornaments", "Flat, quick prints for a window or a tree.", "snowflake ornament", "White", "Light blue"),
    ]

    /// Every idea, with complete ones first and then the ones closest to complete.
    public static func matches(for shelf: [Filament]) -> [IdeaMatch] {
        // PLA first, because parts in different materials often don't stick together.
        func rank(_ need: Idea.Need, _ filament: Filament) -> Double? { need.distance(to: filament).map { $0 + (filament.material == "PLA" ? 0 : 100) } }
        return all.enumerated().map { order, idea -> (Int, IdeaMatch) in
            var match = IdeaMatch(idea: idea, have: [], missing: [])
            for need in idea.needs {
                // One roll can't stand in for two of the colors.
                let free = shelf.filter { filament in !match.have.contains { $0.filament.key == filament.key } }
                let best = free.compactMap { filament in rank(need, filament).map { (filament, $0) } }.min { $0.1 < $1.1 }
                if let best { match.have.append((need, best.0)) } else { match.missing.append(need) }
            }
            return (order, match)
        }
        .sorted { ($0.1.missing.count, $0.0) < ($1.1.missing.count, $1.0) }
        .map(\.1)
    }

    /// The filaments the app suggests buying.
    static func choices(_ catalog: ColorCatalog) -> [Filament] {
        catalog.entries.filter { ["PLA Basic", "PLA Matte"].contains($0.line) && $0.hexes.count == 1 }.map(\.filament)
    }

    /// Colors worth buying: first the ones that complete an idea, then the ones least like anything on the shelf.
    public static func buyNext(for shelf: [Filament], catalog: ColorCatalog = .bambu, limit: Int = 8) -> [BuySuggestion] {
        let choices = choices(catalog)
        var completes: [String: [Idea]] = [:]
        for match in matches(for: shelf) where match.missing.count == 1 {
            let need = match.missing[0]
            guard let best = choices.compactMap({ choice in need.distance(to: choice).map { (choice, $0) } }).min(by: { $0.1 < $1.1 }) else { continue }
            completes[best.0.key, default: []].append(match.idea)
        }
        var picked = choices.filter { completes[$0.key] != nil }
            .sorted { (completes[$0.key]!.count, $1.color) > (completes[$1.key]!.count, $0.color) }
            .prefix(limit)
            .map { BuySuggestion(filament: $0, completes: completes[$0.key]!) }
        guard !shelf.isEmpty else { return picked }
        var known = shelf.filter { $0.hexes.count == 1 } + picked.map(\.filament)
        while picked.count < limit {
            let gaps = choices.compactMap { choice in
                known.map { ($0, ColorDistance.between($0.hexes[0], choice.hexes[0])) }.min { $0.1 < $1.1 }.map { (choice, $0.0, $0.1) }
            }
            guard let widest = gaps.max(by: { $0.2 < $1.2 }), widest.2 > 8 else { break }
            picked.append(BuySuggestion(filament: widest.0, completes: [], closest: widest.1))
            known.append(widest.0)
        }
        return picked
    }
}
