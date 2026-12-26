import FilamentCore
import SwiftUI

/// Picks a filament, either to add a roll or to say what color an unknown roll turned out to be.
struct AddRollView: View {
    var naming: Purchase?
    /// The order this roll came from, when the email did not say what was in it.
    var answering: OrderQuestion?
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var readingLabel = false
    @State private var otherBrand = false
    @State private var brand = ""
    @State private var material = "PLA"
    @State private var color = ""

    private let materials = ["PLA", "PETG", "ABS", "ASA", "TPU", "PC", "PA", "PVA"]

    var body: some View {
        NavigationStack {
            List {
                if naming == nil {
                    Picker("Brand", selection: $otherBrand) {
                        Text("Bambu Lab").tag(false)
                        Text("Another brand").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                if otherBrand { otherForm } else { bambuList }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(naming == nil ? "Add a roll" : "Set the color")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $readingLabel) { LabelScanner { code in search = code; readingLabel = false }.ignoresSafeArea() }
        }
    }

    @ViewBuilder private var bambuList: some View {
        Section {
            TextField("Color name or 5-digit code", text: $search).autocorrectionDisabled()
            if LabelScanner.isAvailable { Button("Read the label with the camera") { readingLabel = true } }
        } footer: { Text("The code is printed on the spool label next to the color name.") }
        Section {
            ForEach(matches, id: \.code) { entry in
                Button { choose(entry.filament) } label: {
                    HStack(spacing: 14) {
                        SpoolView(filament: entry.filament, width: 30)
                        VStack(alignment: .leading) {
                            Text(entry.name).font(.body.weight(.semibold))
                            Text("\(entry.line), \(entry.code)").note()
                        }
                    }
                }
                .foregroundStyle(Theme.ink)
            }
        }
        if matches.isEmpty { Text("No Bambu Lab color matches that.").note() }
    }

    private var matches: [ColorCatalog.Entry] {
        let words = search.lowercased().split(separator: " ")
        return ColorCatalog.bambu.entries.filter { entry in
            let text = "\(entry.line) \(entry.name) \(entry.code)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    @ViewBuilder private var otherForm: some View {
        Section {
            TextField("Brand", text: $brand)
            Picker("Material", selection: $material) { ForEach(materials, id: \.self) { Text($0) } }
            TextField("Color", text: $color)
        }
        Section {
            Button("Add to shelf") {
                let color = color.trimmingCharacters(in: .whitespaces)
                choose(Filament(brand: brand.trimmingCharacters(in: .whitespaces), material: material, color: color, hexes: ColorCatalog.approximateHexes(for: color)))
            }
            .disabled([brand, color].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        }
    }

    private func choose(_ filament: Filament) {
        store.change { ledger in
            if let naming { ledger.nameColor(ofPurchase: naming.id, as: filament) }
            else { ledger.add(filament, on: answering?.date ?? Date()) }
            if let answering { ledger.settle(answering) }
        }
        dismiss()
    }
}
