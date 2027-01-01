import Foundation

/// The last few scans, with their photos. They sit in the cache, so they aren't backed up and iOS may clear them when space runs low.
enum ScanLibrary {
    struct Scan: Identifiable, Hashable {
        var folder: URL
        var id: String { folder.lastPathComponent }
        /// The folder is named with the date, a space and what was scanned.
        var date: Date { ScanLibrary.dates.date(from: String(id.prefix(19))) ?? .distantPast }
        var name: String { String(id.dropFirst(20)) }
        var firstModel: URL { folder.appending(path: "model.usdz") }
        /// Extra builds of the same photos, and what they make together.
        var builds: URL { folder.appending(path: "Builds") }
        var improvedModel: URL { folder.appending(path: "improved.plist") }
        /// The first model as it was with a side cut off, kept after it was built again past the edge of the box.
        var cutModel: URL { folder.appending(path: "cut.usdz") }
        /// The first model as it was before it was built again with more of the photos.
        var gapModel: URL { folder.appending(path: "gap.usdz") }
        var wasFilled: Bool { FileManager.default.fileExists(atPath: gapModel.path) }
        /// The model with its small details raised, and the builds that it is made from.
        var sharpModel: URL { folder.appending(path: "sharp.plist") }
        var isSharp: Bool { FileManager.default.fileExists(atPath: sharpModel.path) }
        var wasCut: Bool { FileManager.default.fileExists(atPath: cutModel.path) }
        var isImproved: Bool { FileManager.default.fileExists(atPath: improvedModel.path) }
        /// Photos from walking around the object. A scan that was turned by hand needs other settings.
        var canImprove: Bool { FileManager.default.fileExists(atPath: folder.appending(path: "Checkpoints").path) }
    }

    private static let home = URL.cachesDirectory.appending(path: "Scans")
    private static let kept = 3

    private static var dates: DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        return format
    }

    static func newFolder(for subject: String) -> URL {
        let clean = subject.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-").prefix(60)
        return home.appending(path: "\(dates.string(from: Date())) \(clean.isEmpty ? "Scan" : String(clean))")
    }

    private static var all: [Scan] {
        ((try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []).map(Scan.init).sorted { $0.id > $1.id }
    }

    /// Scans that became a model, newest first.
    static var finished: [Scan] { all.filter { FileManager.default.fileExists(atPath: $0.firstModel.path) } }

    static func prune() { for scan in all.dropFirst(kept) { try? FileManager.default.removeItem(at: scan.folder) } }
}
