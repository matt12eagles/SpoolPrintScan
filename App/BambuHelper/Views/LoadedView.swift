import FilamentCore
import SwiftUI

/// What is in the printer, at the top of Colors.
struct LoadedSummary: View {
    @Environment(Store.self) private var store

    var body: some View {
        NavigationLink(value: ColorsPage.loaded) {
            Panel {
                HStack {
                    Text("In your printer").font(.headline)
                    Spacer()
                    if store.readingRolls { ProgressView() }
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Theme.quiet).accessibilityHidden(true)
                }
                if let slots = store.loadedRolls?.slots, !slots.isEmpty {
                    let filaments = store.loadedFilaments
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(slots) { slot in
                            VStack(spacing: 4) {
                                SlotDot(filament: filaments.first { $0.slot.id == slot.id }?.filament, size: 40)
                                Text(slot.unit == nil ? "Holder" : slot.name).note()
                            }
                        }
                    }
                } else {
                    Text(SavedPrinter.address == nil ? "Show the rolls in your AMS, read from your printer or set by you." : "See which rolls are in your AMS.").note()
                }
            }
        }
        .buttonStyle(.plain)
        .task { await store.refreshRolls() }
    }
}

/// Switches between all colors and the ones in the printer, everywhere rolls are chosen. Hidden while nothing is known to be loaded.
struct RollSource: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Group {
            if !store.loadedPlain.isEmpty {
                Picker("Colors to use", selection: $store.wantsLoadedOnly) {
                    Text("All my colors").tag(false)
                    Text("In my printer").tag(true)
                }.pickerStyle(.segmented)
            }
        }
        .task { await store.refreshRolls() }
    }
}

/// A loaded roll's color, or an empty ring.
private struct SlotDot: View {
    var filament: Filament?
    var size: CGFloat

    var body: some View {
        Group {
            if let filament, let hex = filament.hexes.first { Circle().fill(Color(hex: hex)).overlay(Circle().strokeBorder(Theme.ink.opacity(0.15))) }
            else { Circle().strokeBorder(Theme.quiet, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])) }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(filament?.colorName ?? "Empty")
    }
}

/// The slots of the AMS, read from the printer or set by hand.
struct LoadedView: View {
    @Environment(Store.self) private var store
    @State private var choosing: LoadedRolls.Slot?
    @State private var settingUp = false
    @State private var hasPrinter = SavedPrinter.address != nil

    var body: some View {
        Screen(title: "In your printer", note: note) {
            if let problem = store.rollsProblem { Panel { Text(problem) } }
            if let rolls = store.loadedRolls {
                let filaments = store.loadedFilaments
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rolls.slots) { slot in
                        Button { choosing = slot } label: { row(slot, filaments.first { $0.slot.id == slot.id }?.filament) }
                            .buttonStyle(.plain)
                            .accessibilityHint("Lets you choose the roll")
                    }
                }
                Text("Tap a slot to choose its roll. Models are matched to these rolls first.").note()
                if store.rollsAreByHand {
                    Stepper("AMS units: \(max(1, rolls.units))", value: Binding(get: { max(1, rolls.units) }, set: { store.setRollsByHand(units: $0) }), in: 1...4)
                }
            }
            if store.readingRolls { HStack(spacing: 12) { ProgressView(); Text("Asking your printer") }.frame(minHeight: 48) }
            else if hasPrinter {
                Button(store.loadedRolls == nil || store.rollsAreByHand ? "Read from my printer" : "Check again") { Task { await store.readRolls() } }.buttonStyle(WideButton(filled: true))
            } else {
                Button("Connect my printer") { settingUp = true }.buttonStyle(WideButton(filled: true))
            }
            if !store.rollsAreByHand { Button("Set it myself") { store.setRollsByHand(units: max(1, store.loadedRolls?.units ?? 1)) }.buttonStyle(WideButton()).disabled(store.readingRolls) }
            Text("The app only reads what your printer reports. For rolls without a Bambu Lab tag, that is the material and color set on the printer or in Bambu Handy.").note()
        }
        .task { await store.refreshRolls() }
        .sheet(item: $choosing) { slot in RollChooser(slot: slot) }
        .sheet(isPresented: $settingUp, onDismiss: { hasPrinter = SavedPrinter.address != nil }) {
            PrinterSetupView {
                hasPrinter = true
                Task { await store.readRolls() }
            }
        }
    }

    private var note: String? {
        if store.rollsAreByHand { return "Set by you." }
        return store.rollsReadAt.map { "Read from your printer \($0.formatted(.relative(presentation: .named)))." }
    }

    private func row(_ slot: LoadedRolls.Slot, _ filament: Filament?) -> some View {
        HStack(spacing: 14) {
            Text(slot.unit == nil ? "Holder" : slot.name).font(.headline).frame(width: 62, alignment: .leading)
            SlotDot(filament: filament, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(filament?.colorName ?? "Empty").font(.headline)
                if let filament { Text(filament.fullLine).note() }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 48).contentShape(Rectangle())
    }
}

/// Picks the roll in one slot from the shelf, or from Bambu Lab's colors.
private struct RollChooser: View {
    let slot: LoadedRolls.Slot
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var words = ""

    var body: some View {
        NavigationStack {
            List {
                Button("Empty") { choose(nil) }
                let shelf = filter(store.ledger.shelf.map(\.filament).filter { !$0.hexes.isEmpty })
                if !shelf.isEmpty { Section("Your colors") { rows(shelf) } }
                Section("Bambu Lab colors") { rows(filter(ColorCatalog.bambu.entries.map(\.filament))) }
            }
            .searchable(text: $words, prompt: "Color or material")
            .navigationTitle(slot.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func rows(_ filaments: [Filament]) -> some View {
        ForEach(filaments, id: \.key) { filament in
            Button { choose(filament) } label: {
                HStack(spacing: 12) {
                    SlotDot(filament: filament, size: 28)
                    VStack(alignment: .leading) { Text(filament.colorName); Text(filament.fullLine).note() }
                }
            }.foregroundStyle(Theme.ink)
        }
    }

    private func filter(_ filaments: [Filament]) -> [Filament] {
        let wanted = words.lowercased().split(separator: " ")
        return filaments.filter { filament in wanted.allSatisfy { "\(filament.colorName) \(filament.fullLine)".lowercased().contains($0) } }
    }

    private func choose(_ filament: Filament?) {
        store.setRoll(filament, in: slot.id)
        dismiss()
    }
}
