import Foundation

/// The models in a ZIP, the way model sites pack a download.
public enum ModelArchive {
    /// The paths of the STL and 3MF files inside, sorted by name.
    public static func names(in data: Data) throws -> [String] {
        var found: [String] = []
        _ = try Zip.read(data) { name in
            let parts = name.split(separator: "/")
            // Macs add hidden copies that hold no model.
            if let last = parts.last, !last.hasPrefix("."), parts.first != "__MACOSX", ["stl", "3mf"].contains((name as NSString).pathExtension.lowercased()) { found.append(name) }
            return false
        }
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func mesh(named name: String, in data: Data) throws -> Mesh { try model(named: name, in: data).mesh }

    /// A model with the colors in its file, if it has several.
    public static func model(named name: String, in data: Data) throws -> (mesh: Mesh, colors: FileColors?) {
        try model(file(named: name, in: data), isThreeMF: name.lowercased().hasSuffix("3mf"))
    }

    public static func file(named name: String, in data: Data) throws -> Data {
        guard let file = try Zip.read(data, where: { $0 == name })[name] else { throw ModelFileError.unreadable }
        return file
    }

    /// An STL has no colors.
    public static func model(_ file: Data, isThreeMF: Bool) throws -> (mesh: Mesh, colors: FileColors?) { try isThreeMF ? ThreeMF.load(file) : (STL.read(file), nil) }
}
