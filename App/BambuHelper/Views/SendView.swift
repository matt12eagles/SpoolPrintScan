import BambuEngine
import FilamentCore
import SwiftUI

/// Slices the model on this iPhone, puts it on the printer and says how to start it.
struct SendView: View {
    let name: String
    private let allParts: [ModelPart]
    @State private var oneColor = false
    /// Set when coming from a button that already said "Send".
    private let startsAtOnce: Bool
    @Environment(Store.self) private var store
    /// "P1S". Setting up a printer fills it in.
    @AppStorage("printer") private var printer = ""
    @State private var sender: PrintSender
    /// Nil lets the slicer decide.
    @State private var supports: Bool?
    /// Nil until the person changes it.
    @State private var materialChoice: PrintMaterial?
    /// The last choice, for rolls the app knows nothing about.
    @AppStorage("printMaterial") private var lastMaterial = PrintMaterial.pla
    @State private var settingUp = false
    @State private var writing = false
    @State private var address = SavedPrinter.address
    @State private var began = false

    @MainActor init(name: String, parts: [ModelPart], supports: Bool? = nil, material: PrintMaterial? = nil, startsAtOnce: Bool = false, sender: PrintSender? = nil) {
        self.name = name
        allParts = parts
        // Several colors take much longer and need an AMS, so the person sees them first.
        self.startsAtOnce = startsAtOnce && Set(parts.flatMap(\.rolls)).count == 1
        _supports = State(initialValue: supports)
        _materialChoice = State(initialValue: material)
        _sender = State(initialValue: sender ?? PrintSender())
    }

    /// With one color, everything prints in the first part's biggest color.
    private var parts: [ModelPart] {
        guard oneColor, let first = allParts.first else { return allParts }
        return allParts.map { part in
            var part = part
            part.paint = nil
            part.colorName = first.colorName
            part.hex = first.hex
            return part
        }
    }

    private func rolls(of parts: [ModelPart]) -> [Paint.Roll] {
        parts.flatMap(\.rolls).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private var knownMaterial: PrintMaterial? { PrintMaterial.of(rolls(of: parts), loaded: store.loadedFilaments.map(\.filament), shelf: store.ledger.shelf.map(\.filament)) }
    private var material: PrintMaterial { materialChoice ?? knownMaterial ?? lastMaterial }

    /// The person has PETG, and nothing says whether this print is meant for it.
    private var mustAskMaterial: Bool {
        materialChoice == nil && knownMaterial == nil && (store.loadedFilaments.map(\.filament) + store.ledger.shelf.map(\.filament)).contains { $0.material.uppercased() == PrintMaterial.petg.rawValue }
    }

    private var fits: Bool { Printer.all.contains(printer) }

    var body: some View {
        Screen(title: title, note: name) {
            switch sender.stage {
            case .idle: idle
            case .slicing(let percent, let material, let supports):
                working("Slicing for \(material.rawValue)\(supports ? ", with supports" : "")", Double(percent) / 100)
            case .sending(let part): working("Sending to your printer", part)
            case .sent(let sent): done(sent)
            case .failed(let message):
                Text(message).fixedSize(horizontal: false, vertical: true)
                Button("Try again", action: start).buttonStyle(WideButton(filled: true))
                Button("Change the printer’s details") { settingUp = true }.buttonStyle(WideButton())
                Button("Send feedback") { writing = true }.buttonStyle(WideButton())
            }
        }
        .sheet(isPresented: $writing) { FeedbackView() }
        .sheet(isPresented: $settingUp, onDismiss: { address = SavedPrinter.address }) {
            PrinterSetupView {
                address = SavedPrinter.address
                start()
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = sender.isWorking
            guard startsAtOnce, !began, !mustAskMaterial else { return }
            began = true
            start()
        }
        .onChange(of: sender.isWorking) { _, working in UIApplication.shared.isIdleTimerDisabled = working }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            sender.stop()
        }
        .sensoryFeedback(trigger: sender.stage) { _, stage in
            switch stage {
            case .sent: .success
            case .failed: .error
            default: nil
            }
        }
    }

    private var title: String {
        if case .sent = sender.stage { return "It’s on your printer" }
        return fits ? "Send to my \(printer)" : "Send to my printer"
    }

    private func start() {
        guard fits else { return }
        guard address != nil else { settingUp = true; return }
        sender.start(name, parts, printer: printer, material: material, supports: supports)
    }

    /// The model in the colors it prints in.
    private var picture: some View {
        ModelPreview(parts: parts).frame(height: 260)
            .background(Color(hex: "#D5DCDF"), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityLabel("The model in its print colors")
    }

    @ViewBuilder private var idle: some View {
        picture
        colors
        PrinterPicker()
        UntestedNote(printer: printer)
        materialPicker
        supportsPicker
        Button("Send to my \(fits ? printer : "printer")", action: start).buttonStyle(WideButton(filled: true)).disabled(!fits)
        Text("Your iPhone slices it, which can take a few minutes for a large model. Nothing prints until you start it.").note()
        settings(material)
        if address != nil { Button("Change the printer’s details") { settingUp = true }.buttonStyle(WideButton()) }
    }

    /// Where the roll is in the printer. Nil while that isn't known.
    private func place(of roll: Paint.Roll) -> String? {
        let loaded = store.loadedFilaments
        guard !loaded.isEmpty else { return nil }
        return loaded.first { $0.filament.color == roll.colorName && $0.filament.hexes.first == roll.hex }.map(\.slot.name) ?? "Not loaded"
    }

    private var colors: some View {
        let all = rolls(of: allParts), used = rolls(of: parts)
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Colors in this print")
            if all.count > 1 {
                Picker("Colors", selection: $oneColor) {
                    Text("All \(all.count) colors").tag(false)
                    Text("One color").tag(true)
                }.pickerStyle(.segmented)
            }
            ForEach(used, id: \.self) { roll in
                HStack(spacing: 12) {
                    ColorDot(hex: roll.hex, size: 26)
                    Text(roll.colorName)
                    Spacer()
                    if let place = place(of: roll) { Text(place).note() }
                }
            }
            if used.count > 1 { Text("Several colors need an AMS and take much longer, because the printer flushes out the old color at every change.\(used.count > 4 ? " One AMS holds 4 rolls." : "")").note() }
        }
    }

    private var materialPicker: some View {
        let misfits = material.misfits(rolls(of: parts), loaded: store.loadedFilaments.map(\.filament), shelf: store.ledger.shelf.map(\.filament)).map(\.colorName)
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Filament")
            MaterialPicker(material: Binding(get: { material }, set: { materialChoice = $0; lastMaterial = $0 }))
            if !misfits.isEmpty { Text("\(misfits.formatted(.list(type: .and))) \(misfits.count == 1 ? "isn’t a \(material.rawValue) roll" : "aren’t \(material.rawValue) rolls") on your list. Load \(material.rawValue) for this print, or choose the other filament.").note() }
        }
    }

    private var supportsPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Supports")
            Picker("Supports", selection: $supports) {
                Text("If needed").tag(Bool?.none)
                Text("On").tag(Bool?.some(true))
                Text("Off").tag(Bool?.some(false))
            }.pickerStyle(.segmented)
        }
    }

    private func settings(_ material: PrintMaterial) -> some View {
        Text("Set up for \(material.rawValue) on the textured plate, with a 0.4 mm nozzle and 0.2 mm layers. Don’t use it with other filament.\(material == .petg ? " \(MaterialPicker.petgTip)" : "")").note()
    }

    private func working(_ step: String, _ part: Double) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ProgressView(value: part) { Text(step).font(.headline) } currentValueLabel: { Text(part, format: .percent.precision(.fractionLength(0))) }
            Text("Keep this screen open until it’s done.").note()
            Button("Stop") { sender.stop() }.buttonStyle(WideButton())
        }
    }

    @ViewBuilder private func done(_ sent: PrintSender.Sent) -> some View {
        picture
        Panel {
            Text("\(Duration.seconds(sent.print.time).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2))), \(sent.print.grams.formatted(.number.precision(.fractionLength(0)))) g of \(sent.material.rawValue)").font(.headline)
            if sent.addedSupports { Text("Parts of it hang in mid-air, so the app added supports. You break them off afterward.").note() }
            else if sent.print.needsSupports { Text("Parts of it hang in mid-air and supports are off, so they may not print well.").note() }
            ForEach(sent.print.warnings, id: \.self) { Text($0).note() }
        }
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Start it in Bambu Handy")
            step(1, "Clear the plate.")
            step(2, "Open your \(Printer.all.contains(printer) ? printer : "printer") in Bambu Handy. In its settings, choose Files, then Model.")
            step(3, "Find “\(sent.file)” and tap Start Print.")
            step(4, "Match each color to a \(sent.material.rawValue) roll in your AMS, then tap Start Print.")
        }
        if !Printer.confirmed.contains(printer) {
            UntestedNote(printer: printer)
            Button("Tell us how it printed") { writing = true }.buttonStyle(WideButton())
        }
        settings(sent.material)
        colors
        VStack(alignment: .leading, spacing: 12) {
            materialPicker
            supportsPicker
            Button("Slice and send again", action: start).buttonStyle(WideButton())
            Text("This puts a second file on the printer. The first one stays there.").note()
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.headline)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// PLA or PETG, for everything that gets sliced.
struct MaterialPicker: View {
    @Binding var material: PrintMaterial
    static let petgTip = "Dry the roll first if you can, and put a little glue stick on the plate so the print comes off easily."

    var body: some View {
        Picker("Filament", selection: $material) { ForEach(PrintMaterial.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
    }
}

/// Sets the printer up in three steps: find it, get its access code, connect. Saves only what worked.
struct PrinterSetupView: View {
    var saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = PrinterSearch()
    @State private var chosen: FoundPrinter?
    @State private var typing = false
    @State private var host = SavedPrinter.address?.host ?? ""
    @State private var code = ""
    @State private var checking = false
    @State private var message: String?
    @FocusState private var codeFocused: Bool
    @AppStorage("printer") private var model = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if typing { typed } else if let chosen { picked(chosen) } else { onWiFi }
                } header: { StepHeader(number: 1, title: "Find your printer", isDone: hasPrinter, isNext: !hasPrinter) } footer: { if let hint { Text(hint) } }
                codeStep
                connectStep
                if SavedPrinter.address != nil {
                    Section { Button("Forget this printer", role: .destructive) { SavedPrinter.remove(); dismiss() } }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.background)
            .navigationTitle("Your printer").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { search.start() }
            .onDisappear { search.stop() }
            .onChange(of: search.found) { _, found in
                if chosen == nil, found.count == 1 { chosen = found[0] }
            }
            .onChange(of: chosen) { message = nil }
        }
    }

    private var hasPrinter: Bool { !address.isEmpty }
    private var isReady: Bool { !checking && hasPrinter && !trimmedCode.isEmpty }

    private var codeStep: some View {
        Section {
            directions.fixedSize(horizontal: false, vertical: true)
            TextField("Type the code here", text: $code)
                .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.title3.monospaced()).padding(12)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.tint, lineWidth: codeFocused ? 2 : 1))
                .focused($codeFocused).submitLabel(.go).onSubmit(connect)
                .accessibilityLabel("Access code")
        } header: { StepHeader(number: 2, title: "Get its access code", isDone: !trimmedCode.isEmpty, isNext: hasPrinter && trimmedCode.isEmpty) } footer: {
            Text("The round arrow beside the code makes a new one, so leave it alone. Leave LAN Only Mode off too, so Bambu Handy keeps working. You only do this once.")
        }
        .listRowSeparator(.hidden).disabled(!hasPrinter).opacity(hasPrinter ? 1 : 0.45)
    }

    private var directions: Text {
        switch Printer.screen(of: chosen?.model ?? model) {
        case .arrows: Text("Walk over to your printer. With the arrows, go to the gear \(Image(systemName: "gearshape.fill")) on the left of its screen, then down the list to **Access Code**, just below **IP**.")
        case .small: Text("Walk over to your printer. On its screen, open **Settings**, then **LAN Only Mode** or the network page. The **Access Code** may be on a later page, so swipe through.")
        default: Text("Walk over to your printer. On its screen, open **Settings**, then **LAN Only**. On some printers it’s under **Network**. The **Access Code** is on that page.")
        }
    }

    private var connectStep: some View {
        Section {
            Button(checking ? "Connecting" : "Connect", action: connect).buttonStyle(WideButton(filled: true)).disabled(!isReady)
            if let message { Text(message).fixedSize(horizontal: false, vertical: true) }
        } header: { StepHeader(number: 3, title: "Connect", isDone: false, isNext: isReady) } footer: {
            Text("The code is kept in this iPhone’s keychain and only sent to your printer. Nothing prints yet.")
        }
        .listRowSeparator(.hidden)
    }

    private func label(_ printer: FoundPrinter) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(printer.model.map { "Bambu Lab \($0)" } ?? "Bambu Lab printer")
            Text("Serial number ends in \(String(printer.serial.suffix(4)))").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func picked(_ printer: FoundPrinter) -> some View {
        label(printer)
        Button("Use a different printer") { chosen = nil }
    }

    @ViewBuilder private var onWiFi: some View {
        ForEach(search.found) { printer in
            Button { chosen = printer } label: {
                HStack { label(printer); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary) }.contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
        }
        if search.isLooking { HStack(spacing: 10) { ProgressView(); Text("Looking for your printer") } }
        else { Button("Look again") { search.start() } }
        if search.isBlocked, !search.isLooking, let settings = URL(string: UIApplication.openSettingsURLString) { Link("Open SpoolPrintScan’s settings", destination: settings) }
        Button("Type the IP address instead") { typing = true }
    }

    private var hint: String? {
        if typing { return "It’s just above the access code on the printer’s screen, next to IP." }
        if chosen != nil { return nil }
        if !search.found.isEmpty { return "Tap yours. The serial number is also on the printer." }
        if search.isLooking { return "Your iPhone may ask to let SpoolPrintScan use the local network. Allow it, or the app can’t find the printer." }
        if search.isBlocked { return "The app couldn’t use your Wi-Fi. Check that this iPhone is on it, and that Local Network is on in SpoolPrintScan’s settings." }
        return "No printer answered. Check that it’s on and that this iPhone is on the same Wi-Fi."
    }

    @ViewBuilder private var typed: some View {
        TextField("IP address, like 192.168.1.20", text: $host).keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
        Button("Find it on the Wi-Fi instead") { typing = false }
    }

    private var address: String { typing ? host.trimmingCharacters(in: .whitespacesAndNewlines) : chosen?.host ?? "" }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func connect() {
        guard isReady else { return }
        codeFocused = false
        search.stop()
        checking = true
        message = nil
        Task {
            defer { checking = false }
            do {
                let printer = try await PrinterLink.check(host: address, code: trimmedCode)
                try SavedPrinter.save(printer, code: trimmedCode)
                if let found = Printer.model(serial: printer.serial) { model = found }
                dismiss()
                saved()
            } catch { message = PrintSender.words(for: error) }
        }
    }
}

/// The number and name of a step, with a check mark once it's done.
private struct StepHeader: View {
    let number: Int
    let title: String
    let isDone: Bool
    let isNext: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isDone ? "checkmark.circle.fill" : isNext ? "\(number).circle.fill" : "\(number).circle").font(.title2)
            Text(title).font(.headline)
        }
        .foregroundStyle(isDone || isNext ? Theme.ink : Color.secondary)
        .textCase(nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(number), \(title)\(isDone ? ", done" : "")")
        .accessibilityAddTraits(.isHeader)
    }
}
