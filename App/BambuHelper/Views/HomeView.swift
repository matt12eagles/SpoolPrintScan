import FilamentCore
import SwiftUI

/// Where the app starts: the three things people come for, in the order they usually need them.
struct HomeView: View {
    @Environment(Store.self) private var store
    @State private var showsAbout = false

    var body: some View {
        let shelf = store.ledger.shelf, coming = store.ledger.onTheWay
        let isNew = shelf.isEmpty && coming.isEmpty
        let paint = paints(shelf)
        // The page is laid out for a screen 390 points wide and scaled to fit others.
        GeometryReader { screen in
            let scale = screen.size.width / 390
            ScrollView {
                ZStack(alignment: .topLeading) {
                    Strand(path: Self.first, hexes: [paint[0]])
                    Strand(path: Self.second, hexes: [paint[1]])
                    PictureView(name: "spool-100", zones: [[paint[0]]]).frame(width: 214, height: 265).offset(x: -18, y: 38)
                    PictureView(name: "vase", zones: [[paint[0]]]).frame(width: 121, height: 150).offset(x: 254, y: 374)
                    PictureView(name: "nozzle", zones: [["#D8A03A"]]).frame(width: 103, height: 120).offset(x: 264, y: 288)
                    scanning(paint).offset(x: -8, y: 520)
                    step("What colors do we have?", shelfNote(shelf, coming), width: 190) { if isNew { store.openMailboxes() } else { store.tab = .colors } } extra: { dots(shelf) }
                        .offset(x: 188, y: 82)
                    step("What can I print?", !Features.thingiverseSearch ? "Find a model, then pick your colors." : shelf.isEmpty ? "Popular models, and the colors they need." : "Popular models, matched to your colors.", width: 220) { store.tab = .print } extra: { EmptyView() }
                        .offset(x: 22, y: 328)
                    step("Scan something to print", ScanView.isSupported ? "Walk around it with your iPhone." : "This needs an iPhone Pro.", width: 196) {
                        if ScanView.isSupported { store.scanObject() } else { store.tab = .make }
                    } extra: { EmptyView() }
                        .offset(x: 186, y: 548)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("SpoolPrintScan").font(.system(size: 28, weight: .bold)).fontWidth(.expanded).accessibilityAddTraits(.isHeader)
                        Text("Made by matt12eagles").font(.system(size: 14)).foregroundStyle(Theme.quiet)
                    }
                    .accessibilitySortPriority(1)
                    .offset(x: 22, y: 6)
                    Button { showsAbout = true } label: {
                        Image(systemName: "info.circle").font(.system(size: 22)).foregroundStyle(Theme.quiet).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("About, privacy and licenses")
                    .offset(x: 336, y: 4)
                }
                .frame(width: 390, height: 690, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: screen.size.width, height: 690 * scale, alignment: .topLeading)
            }
        }
        .background(Theme.background)
        .foregroundStyle(Theme.ink)
        .sheet(isPresented: $showsAbout) { AboutView() }
    }

    /// From the roll into the nozzle.
    private static let first = Path { path in
        path.move(to: CGPoint(x: 62, y: 178))
        path.addCurve(to: CGPoint(x: 130, y: 284), control1: CGPoint(x: 54, y: 268), control2: CGPoint(x: 70, y: 284))
        path.addLine(to: CGPoint(x: 268, y: 284))
        path.addCurve(to: CGPoint(x: 316, y: 318), control1: CGPoint(x: 300, y: 284), control2: CGPoint(x: 316, y: 290))
    }

    /// From the print to the object being scanned.
    private static let second = Path { path in
        path.move(to: CGPoint(x: 314, y: 467))
        path.addCurve(to: CGPoint(x: 250, y: 518), control1: CGPoint(x: 314, y: 507), control2: CGPoint(x: 300, y: 518))
        path.addLine(to: CGPoint(x: 96, y: 518))
        path.addCurve(to: CGPoint(x: 62, y: 612), control1: CGPoint(x: 40, y: 518), control2: CGPoint(x: 62, y: 572))
    }

    private func step(_ title: String, _ note: String, width: CGFloat, action: @escaping () -> Void, @ViewBuilder extra: () -> some View) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 24, weight: .heavy)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Text(note).font(.system(size: 15)).foregroundStyle(Theme.quiet).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                extra()
            }
            .frame(width: width, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The colors on the shelf.
    private func dots(_ shelf: [Ledger.Item]) -> some View {
        HStack(spacing: 5) {
            ForEach(shelf.prefix(7)) { item in
                Circle().fill(LinearGradient(colors: item.filament.hexes.isEmpty ? [Color(hex: "#C5CED2")] : item.filament.hexes.map(Color.init(hex:)), startPoint: .leading, endPoint: .trailing))
                    .overlay(Circle().strokeBorder(Theme.ink.opacity(0.15))).frame(width: 21, height: 21)
            }
        }
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func shelfNote(_ shelf: [Ledger.Item], _ coming: [Ledger.Item]) -> String {
        if shelf.isEmpty && coming.isEmpty { return "Start here. The app finds the filament you ordered in your email." }
        let here = "\(rolls(shelf.reduce(0) { $0 + $1.rolls })) on your shelf"
        return coming.isEmpty ? "\(here)." : "\(here), \(coming.reduce(0) { $0 + $1.rolls }) on the way."
    }

    private static let samples = ["#FF9016", "#0086D6", "#00AE42", "#EC008C", "#F4EE2A"]

    /// Five colors to paint the pictures with: the liveliest on the shelf, then samples that don't look like those.
    private func paints(_ shelf: [Ledger.Item]) -> [String] {
        var chosen: [String] = []
        let lively = shelf.compactMap { $0.filament.hexes.count == 1 ? $0.filament.hexes[0] : nil }.filter { Self.liveliness($0) > 0.35 }.sorted { Self.liveliness($0) > Self.liveliness($1) }
        for hex in lively + Self.samples where chosen.count < 5 && chosen.allSatisfy({ ColorDistance.between($0, hex) > 18 }) { chosen.append(hex) }
        for hex in Self.samples where chosen.count < 5 { chosen.append(hex) }
        return chosen
    }

    private static func liveliness(_ hex: String) -> Double {
        let value = Int(hex.dropFirst().prefix(6), radix: 16) ?? 0, parts = [value >> 16 & 255, value >> 8 & 255, value & 255]
        return Double(parts.max()! - parts.min()!) / 255
    }

    /// The same dinosaur, half of it still the net of triangles that a scan makes.
    private func scanning(_ paint: [String]) -> some View {
        ZStack {
            PictureView(name: "dino", zones: [[paint[1]], [paint[0]]]).mask(alignment: .trailing) { GeometryReader { Rectangle().frame(width: $0.size.width * 0.5).offset(x: $0.size.width * 0.5) } }
            PictureView(name: "wire", zones: []).mask { GeometryReader { Rectangle().frame(width: $0.size.width * 0.5) } }
        }
        .frame(width: 198, height: 156)
    }
}
