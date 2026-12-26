import FilamentCore
import SwiftUI
import UniformTypeIdentifiers

/// Pages that open from Colors.
enum ColorsPage: String { case mailboxes, buy, loaded }

struct ShelfView: View {
    @Environment(Store.self) private var store
    @State private var choosingFile = false
    @State private var addingRoll = false
    @State private var imported: String?

    private struct Group: Identifiable {
        var name: String
        var items: [Ledger.Item]
        var id: String { name }
    }

    var body: some View {
        let shelf = store.ledger.shelf
        let coming = store.ledger.onTheWay
        @Bindable var store = store
        NavigationStack(path: $store.colorsPath) {
            Screen(title: "Colors", note: shelf.isEmpty ? nil : "\(rolls(shelf.reduce(0) { $0 + $1.rolls })) in \(shelf.count) \(shelf.count == 1 ? "filament" : "filaments").") {
                LoadedSummary()
                if shelf.isEmpty && coming.isEmpty { empty }
                if !(shelf.isEmpty && coming.isEmpty) {
                    HStack(spacing: 12) {
                        NavigationLink("Scan mailboxes", value: ColorsPage.mailboxes).buttonStyle(WideButton())
                        NavigationLink("Buy next", value: ColorsPage.buy).buttonStyle(WideButton())
                    }
                }
                if !coming.isEmpty { rack(Group(name: "On the way", items: coming), onTheWay: true) }
                ForEach(groups(shelf)) { rack($0, onTheWay: false) }
                if !shelf.isEmpty || !coming.isEmpty {
                    Text("Colors for brands other than Bambu Lab are approximate.").note()
                }
            }
            .toolbar {
                Menu {
                    Button("Add a roll by hand", systemImage: "plus") { addingRoll = true }
                    Button("Import an inventory file", systemImage: "square.and.arrow.down") { choosingFile = true }
                } label: { Label("Add", systemImage: "plus") }
            }
            .navigationDestination(for: String.self) { RollView(id: $0) }
            .navigationDestination(for: ColorsPage.self) { page in
                switch page {
                case .mailboxes: MailboxesView()
                case .buy: BuyNextView()
                case .loaded: LoadedView()
                }
            }
        }
        .sheet(isPresented: $addingRoll) { AddRollView() }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result, let count = store.importInventory(from: url) else { return }
            imported = count == 0 ? "Everything in that file is already here." : "Added \(rolls(count))."
        }
        .alert(imported ?? "", isPresented: Binding(get: { imported != nil }, set: { if !$0 { imported = nil } })) { Button("OK", role: .cancel) {} }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your shelf is empty. Connect a mailbox to find the filament you have ordered.").note()
            NavigationLink("Connect a mailbox", value: ColorsPage.mailboxes).buttonStyle(WideButton(filled: true))
            Button("Import an inventory file") { choosingFile = true }.buttonStyle(WideButton())
            Button("Add a roll by hand") { addingRoll = true }.buttonStyle(WideButton())
        }
    }

    private func groups(_ items: [Ledger.Item]) -> [Group] {
        Dictionary(grouping: items) { $0.filament.brand == "Bambu Lab" ? $0.filament.line : $0.filament.brand }
            .map { Group(name: $0.key.isEmpty ? "Other" : $0.key, items: $0.value.sorted { $0.filament.color < $1.filament.color }) }
            .sorted { ($0.items.count, $1.name) > ($1.items.count, $0.name) }
    }

    private func rack(_ group: Group, onTheWay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeading(group.name)
            ForEach(group.items) { item in
                NavigationLink(value: item.id) { row(item, onTheWay: onTheWay) }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.filament.colorName), \(item.filament.fullLine), \(rolls(item.rolls))\(onTheWay ? ", on the way" : item.percentLeft.map { ", \($0)% left" } ?? "")")
                    .accessibilityAddTraits(.isButton)
            }
        }
    }

    /// A roll with its filament pulled out. The strand is as long as what's left on the roll.
    private func row(_ item: Ledger.Item, onTheWay: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            SpoolView(filament: item.filament, percentLeft: item.percentLeft, width: 58).zIndex(1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.filament.colorName).font(.headline)
                    Spacer()
                    Text(item.rolls > 1 || item.percentLeft == nil ? rolls(item.rolls) : "\(item.percentLeft!)% left").note()
                }
                .padding(.leading, 14)
                GeometryReader { space in
                    let share = Double(item.percentLeft ?? 100) / 100
                    Strand(path: Path { path in
                        path.move(to: CGPoint(x: -24, y: 7))
                        path.addLine(to: CGPoint(x: max(12, (space.size.width - 10) * share), y: 7))
                    }, hexes: item.filament.hexes, width: 11)
                }
                .frame(height: 14)
                .opacity(onTheWay ? 0.45 : 1)
            }
            .padding(.bottom, 8)
        }
        .contentShape(Rectangle())
    }
}
