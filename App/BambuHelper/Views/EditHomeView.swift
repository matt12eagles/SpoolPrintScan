import FilamentCore
import SwiftUI
import UniformTypeIdentifiers

/// The Edit tab. Every model opens here, whether it came from a file, the search or a scan.
struct EditHomeView: View {
    @Environment(Store.self) private var store
    @State private var choosingFile = false

    /// Every type known for these files, because other apps, such as Bambu Lab's, bring their own type for 3MF.
    static let types = ["stl", "3mf", "zip"].flatMap { UTType.types(tag: $0, tagClass: .filenameExtension, conformingTo: nil) }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Screen(title: "Edit", note: "Resize a model, change its colors or add text, then get it to your printer.") {
                if store.openingModel { HStack(spacing: 12) { ProgressView(); Text("Opening the model") } }
                Choice(title: "Open a model file", note: "An STL, 3MF or ZIP you downloaded.") { choosingFile = true }.disabled(store.openingModel)
                Choice(title: "Find a model", note: "Search for something to print and open it here.") { store.tab = .print }
                Choice(title: "Scan an object", note: "Make a model of something you have, or open a recent scan.") { store.tab = .scan }
            }
            .navigationDestination(isPresented: Binding(get: { store.model != nil }, set: { if !$0 { store.model = nil } })) {
                if let model = store.model { EditView(edit: model, scan: store.modelScan) }
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: Self.types) { result in
            if case .success(let url) = result { store.openModel(at: url) }
        }
        .sheet(isPresented: Binding(get: { store.archive != nil }, set: { if !$0 { store.archive = nil } })) {
            if let archive = store.archive {
                NavigationStack {
                    List(archive.entries, id: \.self) { entry in
                        Button(entry.title) { store.openModel(entry, in: archive) }.foregroundStyle(Theme.ink)
                    }
                    .navigationTitle(archive.entries.first?.plate == nil ? "Choose a model" : "Choose a plate").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { store.archive = nil } } }
                }
            }
        }
    }
}

/// A tappable panel with a title and a line about it.
struct Choice: View {
    var title: String
    var note: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Panel {
                Text(title).font(.headline)
                Text(note).note().multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
