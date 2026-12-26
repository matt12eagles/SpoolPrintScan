import Foundation

/// Reads a free-text product title, such as an Amazon listing.
enum FilamentTitle {
    private static let accessories = #"(?i)\b(build plate|nozzles?|hot ?end|extruder|dryer|dry box|desiccant|silica|storage|holder|rack|vacuum|scraper|glue|cutters?|lights?|resin|cleaning|3d pen|enclosure|bearings?|sensor|hardware kit)\b"#
    private static let materials = #"(?i)\b(PLA|PETG|ABS|ASA|TPU|PCTG|HIPS|PVA|Nylon)\b(\s*\d{2}A)?"#
    private static let brands = ["Bambu Lab", "AMOLEN", "ELEGOO", "SUNLU", "ERYONE", "OVERTURE", "eSUN", "Polymaker", "HATCHBOX", "Creality", "Anycubic", "Inland", "JAYO", "GEEETECH", "Prusament", "Duramic", "TTYT3D", "iSANMATE", "ZIRO", "3D Solutech"]
    private static let base = "black|white|gr[ae]y|silver|red|orange|yellow|green|blue|purple|violet|pink|magenta|fuchsia|cyan|teal|turquoise|brown|beige|gold|bronze|copper|ivory|tan|clear|transparent|natural"
    private static let woods = "walnut|cherry|bamboo|ebony|oak|birch|rosewood|mahogany|maple"
    private static let modifiers = "dark|light|bright|deep|neon|fluorescent|galaxy|liquid|transparent|translucent|clear|sky|navy|royal|forest|grass|army|olive|mint|lime|army|jade|cool|warm|pearl|space|hot|baby|rose|wine|blood|lake|sea|army|sunny|burnt|true|pure|cold|matte"

    static func parse(_ title: String) -> [Found] {
        guard title.firstMatch(accessories) == nil, let material = title.firstMatch(materials),
              title.firstMatch(#"(?i)filament|1\.75\s*mm|2\.85\s*mm|3d print"#) != nil
        else { return [] }

        let isWood = title.firstMatch(#"(?i)\bwood\b"#) != nil
        let isDual = title.firstMatch(#"(?i)\b(dual|two|tri|triple|multi)[ -]?(colou?r|tone)"#) != nil
        let isGradient = title.firstMatch(#"(?i)\b(gradient|rainbow)\b"#) != nil
        let isSilk = title.firstMatch(#"(?i)\bsilk\b|\bshiny\b"#) != nil
        var finish = ""
        if isWood { finish = "Wood" }
        else if isDual { finish = isSilk ? "Silk dual color" : "Dual color" }
        else if isGradient { finish = isSilk ? "Silk gradient" : "Gradient" }
        else if isSilk { finish = "Silk" }
        else if title.firstMatch(#"(?i)rapid pla\s*(\+|plus)"#) != nil { finish = "Rapid PLA Plus" }
        else if title.firstMatch(#"(?i)\bmatte\b"#) != nil { finish = "Matte" }
        else if title.firstMatch(#"(?i)pla\s*(\+|plus|pro)"#) != nil { finish = "Plus" }

        let brand = brands.first { title.range(of: $0, options: .caseInsensitive) != nil } ?? title.split(separator: " ").first.map(String.init) ?? ""
        let shade = material[2].trimmingCharacters(in: .whitespaces)
        let kind = material[1].lowercased() == "nylon" ? "Nylon" : material[1].uppercased()
        func filament(_ color: String) -> Filament {
            Filament(brand: brand, material: shade.isEmpty ? kind : "\(kind) \(shade.uppercased())", finish: finish, color: color, hexes: ColorCatalog.approximateHexes(for: color))
        }

        // `4 x 200g` or `200g x 4`: several small rolls. `1kg x 2` or `2 Pack`: several full ones.
        let weight = grams(in: title) ?? 1000
        let count = title.firstMatch(#"(?i)\b(\d{1,2})\s*[x×*]\s*\d+(?:\.\d+)?\s*k?g\b"#)?[1]
            ?? title.firstMatch(#"(?i)\d+(?:\.\d+)?\s*k?g\s*(?:/\s*spool\s*)?[x×*]\s*(\d{1,2})\b"#)?[1]
            ?? title.firstMatch(#"(?i)\b(\d{1,2})[ -]?(?:packs?|rolls|spools)\b"#)?[1]
        let rolls = max(1, count.flatMap { Int($0) } ?? 1)

        let colors = isWood ? woodColors(in: title) : colorRuns(in: title)
        if rolls > 1, colors.count == rolls { return colors.map { Found(filament: filament($0), quantity: 1, grams: weight) } }
        if colors.count > 1, !isDual, !isGradient, title.contains("+") { return colors.map { Found(filament: filament($0), quantity: 1, grams: weight) } }
        let color: String
        if isDual { color = colors.suffix(2).joined(separator: " / ") }
        else { color = colors.last ?? "" }
        return [Found(filament: filament(color), quantity: rolls, grams: weight)]
    }

    static func color(in text: String) -> String? { colorRuns(in: text).last }

    /// Color names in the order they appear. "Red Black" is two colors and "Blue Fuchsia" in a gradient is one.
    private static func colorRuns(in title: String) -> [String] {
        let gradient = title.firstMatch(#"(?i)\bgradient\b"#) != nil
        let one = "(?:(?:\(modifiers))\\s+)*(?:\(base))"
        let pattern = gradient ? "(?i)\\b\(one)(?:\\s+\(one))*\\b" : "(?i)\\b(?:blue green|\(one))\\b"
        return title.matches(pattern).map { $0[0] }.filter { $0.lowercased() != "matte" }.map(titleCased).uniqued()
    }

    private static func woodColors(in title: String) -> [String] {
        title.matches("(?i)\\b(?:(?:\(woods))(?:\\s+(?:black|white|red))?(?:\\s+wood)?)\\b").map { titleCased($0[0]) }.uniqued()
    }

    private static func titleCased(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ")
    }
}
