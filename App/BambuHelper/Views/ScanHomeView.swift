import FilamentCore
import SwiftUI

/// The Scan tab. What it makes opens in the Edit tab.
struct ScanHomeView: View {
    @Environment(Store.self) private var store
    @State private var scanning = false
    @State private var scans: [ScanLibrary.Scan] = []
    @State private var improving: ScanLibrary.Scan?
    @State private var sharpening: ScanLibrary.Scan?

    var body: some View {
        NavigationStack {
            Screen(title: "Scan", note: "Turn something you have into a model you can edit and print.") {
                VStack(alignment: .leading, spacing: 12) {
                    Button { scanning = true } label: { picture }.buttonStyle(.plain).accessibilityHidden(true)
                    Button("Scan an object") { scanning = true }.buttonStyle(WideButton(filled: true))
                    Text(ScanView.isSupported ? "Walk around it with your iPhone. The photos and LiDAR become the model." : "This iPhone has no LiDAR, so it can’t scan. It can open a scan made on another iPhone, in Edit.").note()
                }
                .disabled(!ScanView.isSupported)
                if store.openingModel { HStack(spacing: 12) { ProgressView(); Text("Opening the model") } }
                if !scans.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeading("Recent scans")
                        ForEach(scans) { scan in
                            Choice(title: scan.name, note: scan.date.formatted(date: .abbreviated, time: .shortened)) { store.openScan(scan) }.disabled(store.openingModel)
                            if scan.isImproved {
                                Choice(title: "\(scan.name), improved", note: "Several builds joined into one, with weak areas marked.") { store.openScan(scan, improved: true) }.disabled(store.openingModel)
                            }
                            if scan.isSharp {
                                Choice(title: "\(scan.name), sharper", note: "Small raised details brought back from the photos.") { store.openScan(scan, sharp: true) }.disabled(store.openingModel)
                            }
                            if scan.canImprove {
                                Button(scan.isImproved ? "Improve \(scan.name) further" : "Improve \(scan.name)") { improving = scan }.buttonStyle(WideButton())
                            }
                            if scan.canImprove, DepthReader.file != nil {
                                Button("Sharpen details of \(scan.name)") { sharpening = scan }.buttonStyle(WideButton())
                            }
                        }
                        Text("Improve works on spikes, dents and missing sides. Sharpen only brings back small raised details, such as letters. The app keeps your last 3 scans.").note()
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeading("What scans are good for")
                    Text("Figures, toys and decorations. For a part that has to fit something, measure it and model it instead.").note()
                }
                NavigationLink("See which iPhones can scan") { PhonesView() }.buttonStyle(WideButton())
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            ScanIntroView { mesh, name in
                scanning = false
                if let mesh { store.openScan(mesh, name: name, scan: ScanLibrary.finished.first) }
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

    private var picture: some View {
        ZStack { if let image = UIImage(named: "scan.jpg") { Image(uiImage: image).resizable().aspectRatio(5 / 3, contentMode: .fit) } }
            .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}
