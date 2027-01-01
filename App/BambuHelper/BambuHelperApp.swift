import FilamentCore
import SwiftUI

@main
struct BambuHelperApp: App {
    @State private var store = Store.launch()

    @ViewBuilder private var content: some View {
        #if DEBUG
        ScreenshotRoot()
        #else
        RootView()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            content
                .environment(store)
                .tint(Theme.ink)
                // The colors on the shelf are judged against a light background.
                .preferredColorScheme(.light)
        }
    }
}

enum AppTab: String { case home, colors, scan, print, edit }

struct RootView: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.tab) {
            HomeView().tabItem { Label("Home", systemImage: "house") }.tag(AppTab.home)
            ShelfView().tabItem { Label("Colors", systemImage: "square.stack.3d.down.right") }.tag(AppTab.colors)
            ScanHomeView().tabItem { Label("Scan", systemImage: "viewfinder") }.tag(AppTab.scan)
            IdeasView().tabItem { Label("Print", systemImage: "printer") }.tag(AppTab.print)
            EditHomeView().tabItem { Label("Edit", systemImage: "pencil") }.tag(AppTab.edit)
        }
        .onOpenURL { store.openModel(at: $0) }
        // A sign-in from a version with the search has no use here.
        .task { if !Features.thingiverseSearch { Keychain.remove(Thingiverse.keychainName) } }
        .alert("Something went wrong", isPresented: $store.showsProblem) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.problem) }
    }
}
