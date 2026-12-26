import FilamentCore
import SwiftUI

/// Splits a scan into one piece per color, to print one roll at a time and glue together.
struct PiecesView: View {
    let name: String
    let part: ModelPart
    /// The model has text or a base, which stay out of the pieces.
    var hasText = false
    var credit: String?
    /// Steps along the longest side. Only the automated screenshots use fewer.
    var detail = 200
    @State private var progress = 0.0
    @State private var made: Pieces?
    @State private var plates: [Pieces.Plate] = []
    @State private var files: [URL] = []
    @State private var failed: String?
    @State private var apart: Float = 0.6

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let made {
                    Slider(value: $apart, in: 0...1) { Text("Pull the pieces apart") } minimumValueLabel: { Text("Together").note() } maximumValueLabel: { Text("Apart").note() }
                    if files.isEmpty, failed == nil { HStack(spacing: 12) { ProgressView(); Text("Saving the files") } }
                    if !files.isEmpty { ShareLink(items: files) { Text("Send \(files.count) files, one per color") }.buttonStyle(WideButton(filled: true)) }
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeading("Print these")
                        ForEach(plates) { plate in
                            FilamentRow(filament: Filament(brand: "", material: "", color: plate.roll.colorName, hexes: [plate.roll.hex]),
                                        note: (plate.count == 1 ? "1 piece" : "\(plate.count) pieces") + (plate.isTooLarge ? ". Too wide for one 256 mm plate, so spread them over two." : ""))
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeading("Put it together")
                        Text("1. Print each file in its own color. There are no filament swaps, so you don’t need an AMS. Turn on tree supports in Bambu Studio.")
                        Text("2. Try the fit before you glue. Sand an edge that’s too tight.")
                        Text("3. Glue the pieces with super glue. Move the slider to see where each one goes and the line it slides in along.")
                    }.fixedSize(horizontal: false, vertical: true)
                    if made.tooSmall > 0 { Text("\(made.tooSmall == 1 ? "1 patch is" : "\(made.tooSmall) patches are") too small to print and glue, so \(made.tooSmall == 1 ? "it has" : "they have") the color around \(made.tooSmall == 1 ? "it" : "them"). You could paint small details by hand.").note() }
                    if hasText { Text("The text and its base aren’t part of the pieces.").note() }
                    if let credit { Text(credit).note() }
                }
                if let failed { Text(failed) }
            }.padding(20)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            ZStack {
                if let made {
                    ModelPreview(parts: made.pieces.map { ModelPart(name: "Piece", mesh: $0.mesh, colorName: $0.roll.colorName, hex: $0.roll.hex) },
                                 offsets: made.pieces.map { $0.pull * apart * reach }, room: reach)
                        .accessibilityLabel("The pieces of \(name)")
                } else if failed == nil {
                    VStack(spacing: 10) {
                        Text("Splitting the model").font(.headline)
                        ProgressView(value: progress).frame(width: 200)
                        Text("This can take a minute.").note()
                    }
                }
            }.frame(height: 300).frame(maxWidth: .infinity).background(Color(hex: "#D5DCDF"))
        }
        .background(Theme.background)
        .foregroundStyle(Theme.ink)
        .navigationTitle("Pieces to glue")
        .navigationBarTitleDisplayMode(.inline)
        .task { if made == nil { await split() } }
    }

    /// How far a piece moves at most, in millimeters.
    private var reach: Float { max(10, (part.mesh.bounds?.size.max() ?? 0) * 0.25) }

    private func split() async {
        let part = part, name = name, detail = detail
        let (steps, feed) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let work = Task.detached(priority: .userInitiated) { () -> (Pieces, [Pieces.Plate])? in
            defer { feed.finish() }
            return Pieces(part, detail: detail) { feed.yield($0) }.map { ($0, $0.plates()) }
        }
        await withTaskCancellationHandler {
            for await step in steps { progress = step }
            guard let (pieces, laid) = await work.value else {
                if !Task.isCancelled { failed = "This model couldn’t be split. Try fewer colors, or Fill holes under Repair the shape." }
                return
            }
            made = pieces
            plates = laid
            files = await Task.detached(priority: .userInitiated) { (try? Self.save(name, laid)) ?? [] }.value
            if files.isEmpty { failed = "The files couldn’t be saved. Free up some space and try again." }
        } onCancel: { work.cancel() }
    }

    nonisolated private static func save(_ name: String, _ plates: [Pieces.Plate]) throws -> [URL] {
        let folder = URL.temporaryDirectory.appending(path: "Pieces")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try plates.enumerated().map { index, plate in
            let clean = "\(name) \(index + 1) \(plate.roll.colorName)".components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            let file = folder.appending(path: "\(clean).stl")
            try STL.write([ModelPart(name: plate.roll.colorName, mesh: plate.mesh, colorName: plate.roll.colorName, hex: plate.roll.hex)]).write(to: file)
            return file
        }
    }
}
