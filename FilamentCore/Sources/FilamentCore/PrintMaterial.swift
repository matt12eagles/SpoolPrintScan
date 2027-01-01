import Foundation

/// What a print can be sliced for. One print uses one material, because different ones often don't stick together.
public enum PrintMaterial: String, CaseIterable, Sendable {
    case pla = "PLA", petg = "PETG"

    /// The material that all these rolls are known to be made of. Nil when they differ, or when it isn't known for every one.
    public static func of(_ rolls: [Paint.Roll], loaded: [Filament], shelf: [Filament]) -> PrintMaterial? {
        let known = rolls.map { materials(of: $0, loaded: loaded, shelf: shelf) }
        guard !known.isEmpty else { return nil }
        let fits = allCases.filter { material in known.allSatisfy { $0.contains(material.rawValue) } }
        return fits.count == 1 ? fits[0] : nil
    }

    /// The rolls that are known to be made of something else.
    public func misfits(_ rolls: [Paint.Roll], loaded: [Filament], shelf: [Filament]) -> [Paint.Roll] {
        rolls.filter {
            let known = Self.materials(of: $0, loaded: loaded, shelf: shelf)
            return !known.isEmpty && !known.contains(rawValue)
        }
    }

    /// The same color can exist in several materials. What is in the printer counts before what is on the shelf.
    private static func materials(of roll: Paint.Roll, loaded: [Filament], shelf: [Filament]) -> Set<String> {
        func found(_ filaments: [Filament]) -> Set<String> {
            Set(filaments.filter { $0.color == roll.colorName && $0.hexes.first == roll.hex }.map { $0.material.uppercased() })
        }
        let ready = found(loaded)
        return ready.isEmpty ? found(shelf) : ready
    }
}
