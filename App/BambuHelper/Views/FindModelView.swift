import FilamentCore
import SwiftUI

/// The Print tab without the search in the app: find a model in Safari, download it and open it here.
struct FindModelView: View {
    @Environment(Store.self) private var store
    @State private var choosingFile = false

    static let site = URL(string: "https://www.thingiverse.com")!

    /// Thingiverse's own page with results.
    static func results(for words: String) -> URL { site.appending(path: "search").appending(queryItems: [URLQueryItem(name: "q", value: words)]) }

    var body: some View {
        Screen(title: "Print", note: "Find a model on the web, then choose its colors here.") {
            Panel {
                Text("1. Find a model").font(.headline)
                Text("Download an STL, 3MF or ZIP in Safari.").note()
                Link("Open Thingiverse", destination: Self.site).buttonStyle(WideButton(filled: true))
            }
            Panel {
                Text("2. Come back and open it").font(.headline)
                Text("Safari saves it in the Downloads folder.").note()
                Button("Open the downloaded file") { choosingFile = true }.buttonStyle(WideButton(filled: true)).disabled(store.openingModel)
            }
            if !store.ledger.shelf.isEmpty { NavigationLink("Color ideas from your shelf") { IdeaListView() }.font(.subheadline.weight(.semibold)) }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: EditHomeView.types) { result in
            if case .success(let url) = result { store.openModel(at: url) }
        }
    }
}
