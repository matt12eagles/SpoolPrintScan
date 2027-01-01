import FilamentCore
import SwiftUI

struct PrintView: View {
    let name: String
    let parts: [ModelPart]
    @State private var files: (color: URL, plain: URL)?
    @State private var failed = false
    /// Set for a model from Thingiverse.
    var credit: String?
    @AppStorage("printer") private var printer = ""
    @State private var project: ProjectMaker.Made?
    @State private var projectProblem: String?
    @State private var makingProject = false
    /// Nil until the person changes it. Scans nearly always have parts in mid-air, so they start with supports.
    @State private var supportsChoice: Bool?
    @Environment(Store.self) private var store
    @State private var materialChoice: PrintMaterial?
    @AppStorage("printMaterial") private var lastMaterial = PrintMaterial.pla
    /// For the text of an upload. The first part is the model, the others are raised text.
    var isScan = false
    var text = ""

    var body: some View {
        Screen(title: "Get it to the printer", note: "Send it over Wi-Fi and start it in Bambu Handy, or use MakerWorld or your Mac.") {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Straight to your printer")
                NavigationLink(Printer.all.contains(printer) ? "Send to my \(printer)" : "Send to my printer") {
                    SendView(name: name, parts: parts, supports: isScan ? true : nil, material: materialChoice)
                }.buttonStyle(WideButton(filled: true))
                Text("Your iPhone slices it and puts it on the printer. Nothing prints until you start it.").note()
            }
            projectMaker
            if let files {
                VStack(alignment: .leading, spacing: 12) {
                    ShareLink(item: files.color) { Text("Send as 3MF, with colors") }.buttonStyle(WideButton())
                    ShareLink(item: files.plain) { Text("Send as STL, shape only") }.buttonStyle(WideButton())
                }
            } else if failed {
                Text("The files couldn’t be saved. Free up some space and try again.")
            } else {
                HStack(spacing: 12) { ProgressView(); Text("Saving the files") }
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading("With your Mac")
                step(1, "Send the 3MF with AirDrop.")
                step(2, "Open it in Bambu Studio, version 2.5 or newer. It lists the colors, so you can match each one to a roll in your AMS.")
                step(3, "Slice it and print.")
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading("Colors in this print")
                ForEach(colors, id: \.name) { color in
                    FilamentRow(filament: Filament(brand: "", material: "", color: color.name, hexes: [color.hex]), note: color.parts)
                }
            }
            if let credit {
                Text(credit).note()
                Text("Thingiverse doesn’t allow its models to be uploaded to other model sites, so send this one to your printer or your Mac.").note()
            }
        }
        .task {
            let name = name, parts = parts
            files = await Task.detached(priority: .userInitiated) { try? Self.save(name, parts) }.value
            failed = files == nil
        }
    }

    private var projectMaker: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading("Bambu Studio project")
            PrinterPicker()
            MaterialPicker(material: Binding(get: { material }, set: { materialChoice = $0; lastMaterial = $0 }))
            Toggle("Add supports", isOn: Binding(get: { supports }, set: { supportsChoice = $0 }))
                .padding(.horizontal, 14).padding(.vertical, 10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            Text("Supports hold up parts that would print in mid-air. You break them off afterward. On a scan about 19 cm tall they added an hour or so.").note()
            if let project {
                ShareLink(item: project.file) { Text("Save or send the project") }.buttonStyle(WideButton(filled: true))
                Text("Made on this iPhone in \(project.time.formatted(.units(allowed: [.seconds], width: .wide, fractionalPart: .show(length: 1)))). Choose Save to Files to keep it.").note()
                ForEach(project.warnings, id: \.self) { Text($0).note() }
                if credit == nil {
                    Text("Then upload it to MakerWorld, and print it from Bambu Handy.").note()
                    NavigationLink("Get the upload form ready") { UploadView(model: upload) }.buttonStyle(WideButton())
                }
            } else {
                Button { makeProject() } label: {
                    if makingProject { HStack(spacing: 12) { ProgressView(); Text("Making the project") } } else { Text("Save Bambu Studio project") }
                }
                .buttonStyle(WideButton()).disabled(makingProject || printer.isEmpty)
                Text(printer.isEmpty ? "Choose your printer first." : "Set up for \(material.rawValue) on the textured plate, with a 0.4 mm nozzle and 0.2 mm layers.").note()
            }
            if let projectProblem { Text(projectProblem) }
        }
        .onChange(of: printer) { project = nil; projectProblem = nil }
        .onChange(of: material) { project = nil; projectProblem = nil }
        .onChange(of: supports) { project = nil; projectProblem = nil }
    }

    private var material: PrintMaterial {
        materialChoice ?? PrintMaterial.of(parts.flatMap(\.rolls), loaded: store.loadedFilaments.map(\.filament), shelf: store.ledger.shelf.map(\.filament)) ?? lastMaterial
    }
    private var supports: Bool { supportsChoice ?? isScan }

    private func makeProject() {
        makingProject = true
        projectProblem = nil
        let name = name, parts = parts, printer = printer, material = material, supports = supports
        Task {
            defer { makingProject = false }
            do {
                let made = try await ProjectMaker.make(name, parts, printer: printer, material: material, supports: supports)
                if printer == self.printer, material == self.material, supports == self.supports { project = made }
            } catch { projectProblem = error.localizedDescription }
        }
    }

    private var upload: UploadModel {
        let points = parts.flatMap { [$0.mesh.bounds?.low, $0.mesh.bounds?.high].compactMap { $0 } }
        return UploadModel(name: name, size: Mesh(points: points).bounds?.size ?? .zero, colors: parts.flatMap(\.rolls).map(\.colorName), isScan: isScan, text: text)
    }

    private var colors: [(name: String, hex: String, parts: String)] {
        let used = parts.flatMap { part in part.rolls.map { (roll: $0, part: part.name.lowercased()) } }
        return Dictionary(grouping: used, by: \.roll).map { ($0.key.colorName, $0.key.hex, $0.value.map(\.part).formatted(.list(type: .and)).localizedCapitalized) }.sorted { $0.0 < $1.0 }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.headline)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    nonisolated private static func save(_ name: String, _ parts: [ModelPart]) throws -> (color: URL, plain: URL) {
        let folder = URL.temporaryDirectory.appending(path: "Print")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        let color = folder.appending(path: "\(clean).3mf"), plain = folder.appending(path: "\(clean).stl")
        try ThreeMF.write(parts, title: name).write(to: color)
        try STL.write(parts).write(to: plain)
        return (color, plain)
    }
}
