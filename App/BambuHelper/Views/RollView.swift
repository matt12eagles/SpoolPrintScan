import FilamentCore
import SwiftUI

struct RollView: View {
    let id: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var naming: Purchase?
    @State private var shownLeft: Double?

    var body: some View {
        let have = store.ledger.shelf.first { $0.id == id }
        let coming = store.ledger.onTheWay.first { $0.id == id }
        if let item = have ?? coming {
            Screen(title: item.filament.colorName, note: item.filament.fullLine) {
                HStack(alignment: .bottom, spacing: 20) {
                    SpoolView(filament: item.filament, percentLeft: item.percentLeft, width: 120)
                    VStack(alignment: .leading, spacing: 4) {
                        if let have { Text("\(rolls(have.rolls)) on the shelf") }
                        if let coming { Text("\(rolls(coming.rolls)) on the way") }
                        if let code = item.filament.code { Text("Color code \(code)").foregroundStyle(Theme.quiet) }
                    }
                }
                if let purchase = item.purchases.first(where: \.needsColor) {
                    Panel {
                        Text("The email didn’t say which color").font(.headline)
                        Text("Set the color of each roll once you know it.").note()
                        Button("Set the color of one roll") { naming = purchase }.buttonStyle(WideButton(filled: true))
                    }
                }
                if have != nil { leftPanel(item) }
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeading("Where it came from")
                    ForEach((have?.purchases ?? []) + (coming?.purchases ?? [])) { purchase in
                        Text("\(rolls(purchase.quantity)) from \(purchase.store), \(purchase.date.formatted(date: .abbreviated, time: .omitted))").note()
                    }
                }
                if coming != nil {
                    Button("Mark as arrived") { store.change { $0.markArrived(item.filament) } }.buttonStyle(WideButton())
                }
                if have != nil {
                    Button("Mark one roll as used up") {
                        store.change { $0.useUpRoll(of: item.filament) }
                        shownLeft = nil
                    }.buttonStyle(WideButton())
                }
            }
            .sheet(item: $naming) { AddRollView(naming: $0) }
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }

    private func leftPanel(_ item: Ledger.Item) -> some View {
        let left = shownLeft ?? Double(item.percentLeft ?? 100)
        return Panel {
            Text(item.percentLeft == nil && shownLeft == nil ? "How much is left on the open roll?" : "About \(Int(left))% left on the open roll").font(.headline)
            Slider(value: Binding(get: { left }, set: { shownLeft = $0 }), in: 0...100, step: 5) { Text("Percent left") } onEditingChanged: { editing in
                if !editing, let shownLeft { store.change { $0.setLeft(Int(shownLeft), for: item.filament) } }
            }
            Text("Email shows what you bought, not what you have used, so set this by eye.").note()
        }
    }
}
