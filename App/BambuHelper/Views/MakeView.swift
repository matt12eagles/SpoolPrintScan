import FilamentCore
import SwiftUI
import UniformTypeIdentifiers

struct MakeView: View {
    @Environment(Store.self) private var store
    @State private var choosingFile = false
    @State private var scanning = false
    @State private var scans: [ScanLibrary.Scan] = []
    @State private var improving: ScanLibrary.Scan?
    @State private var sharpening: ScanLibrary.Scan?

    /// Every type known for these files, because other apps, such as Bambu Lab's, bring their own type for 3MF.
    private static let types = ["stl", "3mf", "zip"].flatMap { UTType.types(tag: $0, tagClass: .filenameExtension, conformingTo: nil) }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Screen(title: "Make", note: "Change a model or scan a real object, then get it to your printer.") {
                if store.openingModel { HStack(spacing: 12) { ProgressView(); Text("Opening the model") } }
                choice("Open a model file", "Open an STL, 3MF or ZIP you downloaded. Pick its color, resize it or add text, then save a Bambu Studio project.") { choosingFile = true }
                    .disabled(store.openingModel)
                choice("Scan an object", ScanView.isSupported ? "Walk around it with your iPhone. The photos and LiDAR become a model you can edit." : "This iPhone has no LiDAR, so it can’t scan. It can open a scan made on another iPhone.") { scanning = true }
                    .disabled(!ScanView.isSupported)
                if !scans.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeading("Recent scans")
                        ForEach(scans) { scan in
                            choice(scan.name, scan.date.formatted(date: .abbreviated, time: .shortened)) { store.openScan(scan) }.disabled(store.openingModel)
                            if scan.isImproved {
                                choice("\(scan.name), improved", "Several builds joined into one, with weak areas marked.") { store.openScan(scan, improved: true) }.disabled(store.openingModel)
                            }
                            if scan.isSharp {
                                choice("\(scan.name), sharper", "Small raised details brought back from the photos.") { store.openScan(scan, sharp: true) }.disabled(store.openingModel)
                            }
                            if scan.canImprove, DepthReader.file != nil {
                                Button("Sharpen details of \(scan.name)") { sharpening = scan }.buttonStyle(WideButton())
                            }
                            if scan.canImprove {
                                Button(scan.isImproved ? "Improve \(scan.name) further" : "Improve \(scan.name)") { improving = scan }.buttonStyle(WideButton())
                            }
                        }
                        Text("The app keeps your last 3 scans.").note()
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeading("What scans are good for")
                    Text("Figures, toys and decorations. For a part that has to fit something, measure it and model it instead.").note()
                }
                NavigationLink("See which iPhones can scan") { PhonesView() }.buttonStyle(WideButton())
            }
            .navigationDestination(isPresented: Binding(get: { store.model != nil }, set: { if !$0 { store.model = nil } })) {
                if let model = store.model { EditView(edit: model) }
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
        .fullScreenCover(isPresented: $scanning) {
            ScanIntroView { mesh, name in
                scanning = false
                if let mesh { store.openScan(mesh, name: name) }
            }
        }
        .fullScreenCover(item: $sharpening) { scan in
            SharpenView(scan: scan) { kept in
                sharpening = nil
                scans = ScanLibrary.finished
                if kept { store.openScan(scan, sharp: true) }
            }
        }
        .fullScreenCover(item: $improving) { scan in
            ImproveView(scan: scan) { worked in
                improving = nil
                scans = ScanLibrary.finished
                if worked { store.openScan(scan, improved: true) }
            }
        }
        .onChange(of: store.wantsScan, initial: true) { _, wanted in
            guard wanted else { return }
            store.wantsScan = false
            scanning = ScanView.isSupported
        }
        .task(id: scanning) { scans = ScanLibrary.finished }
    }

    private func choice(_ title: String, _ note: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Panel {
                Text(title).font(.headline)
                Text(note).note().multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(.plain)
    }
}

struct PhonesView: View {
    private static let pro = [18, 17, 16, 15, 14, 13, 12].flatMap { ["iPhone \($0) Pro", "iPhone \($0) Pro Max"] }
    private static let standard = ["iPhone 18", "iPhone Duo", "iPhone 17", "iPhone 17e", "iPhone Air", "iPhone 16", "iPhone 16 Plus", "iPhone 16e", "iPhone 15", "iPhone 15 Plus", "iPhone 14", "iPhone 14 Plus", "iPhone 13", "iPhone 13 mini", "iPhone 12", "iPhone 12 mini", "iPhone 11, 11 Pro or 11 Pro Max", "iPhone XR, XS or XS Max", "iPhone SE, 2nd or 3rd generation"]
    private static let old = "iPhone X, 8 or earlier"
    @State private var phone = "iPhone 17 Pro"

    var body: some View {
        let scans = Self.pro.contains(phone), runs = phone != Self.old
        Screen(title: "Supported iPhones", note: "Scanning an object needs LiDAR, which only Pro models have. Everything else works on any iPhone with iOS 17 or later.") {
            Panel { Text(ScanView.isSupported ? "This iPhone can do everything, including scanning." : "This iPhone can do everything except scanning.").font(.headline) }
            Panel {
                HStack {
                    Text("Check a model").font(.headline)
                    Spacer()
                    Picker("Check a model", selection: $phone) { ForEach(Self.pro + Self.standard + [Self.old], id: \.self) { Text($0) } }.labelsHidden()
                }
                row("Shelf, ideas and mailboxes", runs)
                row("Edit models", runs)
                row("Scan an object", scans)
                if !scans { Text(runs ? "It can still open a scan made on another iPhone." : "It can’t run iOS 17, so the app won’t install.").note() }
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeading("Can scan")
                Text("iPhone 12 Pro, 13 Pro, 14 Pro, 15 Pro, 16 Pro, 17 Pro and 18 Pro, and the Pro Max of each.").note()
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeading("Can’t scan")
                Text("Every other iPhone, including the standard, mini, Plus, Air, e, SE and Duo models.").note()
            }
        }
    }

    private func row(_ name: String, _ works: Bool) -> some View {
        HStack {
            Text(name)
            Spacer()
            Label(works ? "Works" : "Not supported", systemImage: works ? "checkmark" : "xmark").foregroundStyle(works ? Theme.ink : Theme.quiet)
        }
    }
}
