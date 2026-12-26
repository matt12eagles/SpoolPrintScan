import Foundation

/// The rolls in a printer's AMS and on its spool holder, read from the printer or set by hand.
public struct LoadedRolls: Codable, Equatable, Sendable {
    public struct Slot: Codable, Equatable, Sendable, Identifiable {
        /// Counted from 0. Nil for the spool holder.
        public var unit: Int?
        /// Counted from 0.
        public var place: Int
        /// Such as "PLA". Empty for an empty slot, or a roll the printer knows nothing about.
        public var material: String
        public var hexes: [String]
        /// The roll the person chose for this slot.
        public var chosen: Filament?

        public init(unit: Int?, place: Int, material: String = "", hexes: [String] = [], chosen: Filament? = nil) {
            self.unit = unit
            self.place = place
            self.material = material
            self.hexes = hexes
            self.chosen = chosen
        }

        public var id: String { name }
        public var isEmpty: Bool { chosen == nil && hexes.isEmpty }

        /// "A1" to "D4", as Bambu Handy calls them.
        public var name: String {
            guard let unit else { return place == 0 ? "Spool holder" : "Spool holder \(place + 1)" }
            // The one-slot AMS HT counts from 128.
            if unit >= 128 { return "HT-\(Self.letter(unit - 128))" }
            return "\(Self.letter(unit))\(place + 1)"
        }

        private static func letter(_ number: Int) -> String { String(UnicodeScalar(UInt8(65 + min(25, max(0, number))))) }
    }

    public var slots: [Slot]

    public init(slots: [Slot]) { self.slots = slots }

    /// One AMS with nothing in it, to fill in by hand.
    public static func empty(units: Int = 1) -> LoadedRolls {
        LoadedRolls(slots: (0..<units).flatMap { unit in (0..<4).map { Slot(unit: unit, place: $0) } })
    }

    public var units: Int { Set(slots.compactMap(\.unit)).count }

    /// Nil for a report that doesn't say what is loaded. Printers also send small reports with only what changed.
    init?(report: Data) {
        guard let all = try? JSONSerialization.jsonObject(with: report) as? [String: Any], let print = all["print"] as? [String: Any] else { return nil }
        let units = (print["ams"] as? [String: Any])?["ams"] as? [[String: Any]]
        // Newer printers list their holders in vir_slot, one for each nozzle.
        let holders = print["vir_slot"] as? [[String: Any]] ?? (print["vt_tray"] as? [String: Any]).map { [$0] }
        // Only a full report has the state of the print next to the rolls.
        guard print["gcode_state"] != nil, units != nil || holders != nil else { return nil }
        slots = (units ?? []).flatMap { unit -> [Slot] in
            guard let number = Self.number(unit["id"]) else { return [] }
            return (unit["tray"] as? [[String: Any]] ?? []).compactMap { tray in Self.number(tray["id"]).map { Self.slot(number, $0, tray) } }
        }.sorted { ($0.unit ?? 0, $0.place) < ($1.unit ?? 0, $1.place) }
        let full = (holders ?? []).enumerated().map { Self.slot(nil, $0.offset, $0.element) }
        slots += full.filter { !$0.isEmpty }
        if slots.isEmpty { slots = full }
    }

    private static func number(_ value: Any?) -> Int? { (value as? Int) ?? (value as? String).flatMap { Int($0) } }

    private static func slot(_ unit: Int?, _ place: Int, _ tray: [String: Any]) -> Slot {
        let material = tray["tray_type"] as? String ?? ""
        guard !material.isEmpty else { return Slot(unit: unit, place: place) }
        let listed = tray["cols"] as? [String] ?? [], main = tray["tray_color"] as? String ?? ""
        let hexes = (listed.count > 1 ? listed : [main]).compactMap(FileColors.hex)
        return Slot(unit: unit, place: place, material: material, hexes: hexes.isEmpty ? ["#FFFFFF"] : hexes)
    }

    /// The filament in each slot that isn't empty. What the printer reports is only a material and a color, so the name comes from the
    /// shelf, or else from Bambu Lab's list.
    public func filaments(shelf: [Filament], catalog: ColorCatalog = .bambu) -> [(slot: Slot, filament: Filament)] {
        slots.compactMap { slot in
            if let chosen = slot.chosen { return (slot, chosen) }
            guard let hex = slot.hexes.first else { return nil }
            func closest(_ from: [Filament], within limit: Double) -> Filament? {
                from.filter { $0.hexes.count == slot.hexes.count && $0.material.caseInsensitiveCompare(slot.material) == .orderedSame }
                    .map { filament in (filament, zip(slot.hexes, filament.hexes).map { ColorDistance.between($0, $1) }.max() ?? 0) }
                    .min { $0.1 < $1.1 }.flatMap { $0.1 <= limit ? $0.0 : nil }
            }
            let known = closest(shelf, within: 3) ?? closest(catalog.entries.map(\.filament), within: 2)
            return (slot, known ?? Filament(brand: "", material: slot.material, color: "\(slot.material) \(hex)", hexes: slot.hexes))
        }
    }
}
