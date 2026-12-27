import FilamentCore
import SwiftUI

/// The Print tab: finding a model comes first.
struct IdeasView: View {
    var body: some View { NavigationStack { if Features.thingiverseSearch { SearchView(isTab: true) } else { FindModelView() } } }
}

/// The app's own list of things that suit the colors on the shelf.
struct IdeaListView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let shelf = store.ledger.shelf.map(\.filament)
        let matches = Ideas.matches(for: shelf)
        let ready = matches.filter(\.missing.isEmpty)
        let almost = matches.filter { $0.missing.count == 1 && !$0.have.isEmpty }
        Screen(title: "Color ideas", note: "Things to print in the colors on your shelf.") {
            if !ready.isEmpty { list("You have the colors", ready) }
            if !almost.isEmpty { list("One color short", almost) }
        }
    }

    private func list(_ title: String, _ matches: [IdeaMatch]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title)
            ForEach(matches) { match in
                NavigationLink { IdeaView(match: match) } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.idea.name).font(.headline)
                            if let missing = match.missing.first { Text("Needs \(missing.name.lowercased())").note() }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        ColorStrip(match: match)
                    }
                    .padding(16)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// The colors of an idea side by side. A missing color is an outline.
private struct ColorStrip: View {
    var match: IdeaMatch
    var body: some View {
        HStack(spacing: 3) {
            ForEach(match.have, id: \.need) { item in
                RoundedRectangle(cornerRadius: 3).fill(Color(hex: item.filament.hexes[0]))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.ink.opacity(0.15)))
                    .frame(width: 14, height: 34)
            }
            ForEach(match.missing, id: \.self) { need in
                RoundedRectangle(cornerRadius: 3).strokeBorder(Color(hex: need.hex), style: StrokeStyle(lineWidth: 2, dash: [4, 3])).frame(width: 14, height: 34)
            }
        }
        .accessibilityHidden(true)
    }
}

struct IdeaView: View {
    let match: IdeaMatch

    var body: some View {
        Screen(title: match.idea.name, note: match.idea.note) {
            VStack(alignment: .leading, spacing: 12) {
                if !match.have.isEmpty { SectionHeading("Use from your shelf") }
                ForEach(match.have, id: \.need) { item in FilamentRow(filament: item.filament, note: item.filament.fullLine) }
            }
            if !match.missing.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Still needed")
                    ForEach(match.missing, id: \.self) { need in
                        FilamentRow(filament: Filament(brand: "", material: "", color: need.name, hexes: [need.hex]), note: need.code.map { "Bambu Lab PLA Basic, \($0)" } ?? "Any close shade works")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Group {
                if Features.thingiverseSearch { NavigationLink("Find one on Thingiverse") { SearchView(subject: match.idea.search) } }
                else { Link("Find one on Thingiverse", destination: FindModelView.results(for: match.idea.search)) }
            }
            .buttonStyle(WideButton(filled: true))
            .padding(.horizontal, 20).padding(.vertical, 12).background(Theme.background)
        }
    }
}

struct FilamentRow: View {
    var filament: Filament
    var note: String
    var body: some View {
        HStack(spacing: 14) {
            SpoolView(filament: filament, width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(filament.colorName).font(.headline)
                Text(note).note()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct BuyNextView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let shelf = store.ledger.shelf.map(\.filament) + store.ledger.onTheWay.map(\.filament)
        let scans = store.scanColors.wishes(shelf: shelf)
        let wishes = !Features.thingiverseSearch ? [] : store.searches.wishes(shelf: shelf).filter { wish in !scans.contains { $0.id == wish.id } }
        let buy = Ideas.buyNext(for: shelf).filter { item in !(wishes + scans).contains { $0.filament.key == item.filament.key } }
        Screen(title: "Buy next", note: shelf.isEmpty ? "Fill your shelf and this page shows which colors to add." : "Bambu Lab PLA colors that add the most to your shelf, counting rolls on the way.") {
            if !shelf.isEmpty {
                if !scans.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeading("For your scans")
                        ForEach(scans) { wish in
                            Panel {
                                FilamentRow(filament: wish.filament, note: "\(wish.filament.line), \(wish.filament.code ?? "")")
                                Text("Closer to the real color of \(wish.searches.prefix(3).map { "“\($0)”" }.formatted(.list(type: .and))) than any roll you have.").note()
                            }
                        }
                    }
                }
                if !wishes.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeading("From your searches")
                        ForEach(wishes) { wish in
                            Panel {
                                FilamentRow(filament: wish.filament, note: "\(wish.filament.line), \(wish.filament.code ?? "")")
                                Text("Completes \(wish.models == 1 ? "1 model" : "\(wish.models) models") from your \(wish.searches.count == 1 ? "search" : "searches") for \(wish.searches.prefix(3).map { "“\($0)”" }.formatted(.list(type: .and))).").note()
                            }
                        }
                        Text("Counts models that lack only this color, judged from their photos. The counts stay on this iPhone.").note()
                    }
                }
                list("Finishes a project", buy.filter { !$0.completes.isEmpty })
                list("Unlike anything you have", buy.filter(\.completes.isEmpty))
                if (Features.thingiverseSearch && !store.searches.isEmpty) || !scans.isEmpty { Button(!Features.thingiverseSearch ? "Clear scan colors" : scans.isEmpty ? "Clear search history" : "Clear searches and scan colors") { store.clearSearches() }.buttonStyle(WideButton()) }
            }
        }
    }

    @ViewBuilder private func list(_ title: String, _ items: [BuySuggestion]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title)
                ForEach(items) { item in
                    Panel {
                        FilamentRow(filament: item.filament, note: "\(item.filament.line), \(item.filament.code ?? "")")
                        Text(item.completes.isEmpty ? "The closest you have is \(item.closest?.color ?? "nothing")." : "For \(item.completes.map { $0.name.lowercased() }.formatted(.list(type: .and))).").note()
                    }
                }
            }
        }
    }
}
