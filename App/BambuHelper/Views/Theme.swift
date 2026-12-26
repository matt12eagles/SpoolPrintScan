import FilamentCore
import SwiftUI

enum Theme {
    static let background = Color.white
    static let panel = Color(hex: "#EEF1F3")
    static let ink = Color(hex: "#1B2327")
    static let quiet = Color(hex: "#4A555B")
    static let rail = Color(hex: "#B4BEC3")
    static let flange = Color(hex: "#5D686E")
    static let core = Color(hex: "#7D888E")
}

extension Color {
    init(hex: String) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")).prefix(6), radix: 16) ?? 0x9AA5AA
        self.init(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

/// A roll in its own color, with as much filament as is left on it.
struct SpoolView: View {
    var filament: Filament
    var percentLeft: Int?
    var width: CGFloat = 60

    private var picture: String {
        let left = percentLeft ?? 100
        return left > 85 ? "spool-100" : left > 60 ? "spool-75" : left > 35 ? "spool-50" : "spool-25"
    }

    var body: some View {
        // The picture has room around the roll for its shadow, which may reach past this view.
        let height = width * 4 / 3, whole = width * 1.72
        Color.clear.frame(width: width, height: height)
            .overlay(alignment: .bottom) {
                PictureView(name: picture, zones: [filament.hexes.isEmpty ? ["#C5CED2"] : filament.hexes], small: width <= 64)
                    .frame(width: whole * 420 / 520, height: whole)
                    .offset(x: whole * 0.022, y: whole * 0.135)
            }
            .overlay {
                if filament.hexes.isEmpty {
                    Text("?").font(.system(size: width * 0.36, weight: .bold)).foregroundStyle(Theme.ink).offset(x: -width * 0.22)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A length of filament.
struct Strand: View {
    var path: Path
    var hexes: [String]
    var width: CGFloat = 12

    var body: some View {
        let colors = hexes.isEmpty ? [Color(hex: "#C5CED2")] : hexes.map(Color.init(hex:))
        let paint = LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
        let line = { (share: CGFloat) in StrokeStyle(lineWidth: width * share, lineCap: .round, lineJoin: .round) }
        ZStack {
            path.stroke(.black.opacity(0.28), style: line(0.9)).offset(x: width * 0.15, y: width * 0.6).blur(radius: width * 0.35)
            // A thin edge keeps white filament visible on white.
            path.stroke(Theme.ink.opacity(0.28), style: line(1.08))
            path.stroke(paint, style: line(1))
            path.stroke(.black.opacity(0.13), style: line(0.5)).offset(x: width * 0.16, y: width * 0.2).blur(radius: width * 0.12)
            path.stroke(.white.opacity(0.5), style: line(0.2)).offset(x: -width * 0.14, y: -width * 0.18).blur(radius: width * 0.06)
        }
        .accessibilityHidden(true)
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct Screen<Content: View>: View {
    var title: String
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.largeTitle.bold()).fontWidth(.expanded).accessibilityAddTraits(.isHeader)
                    if let note { Text(note).note() }
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Theme.background)
        .foregroundStyle(Theme.ink)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SectionHeading: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.title3.bold()).accessibilityAddTraits(.isHeader) }
}

extension Text {
    func note() -> some View { font(.subheadline).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true) }
}

struct WideButton: ButtonStyle {
    var filled = false
    var onPanel = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 16)
            .foregroundStyle(filled ? Color.white : Theme.ink)
            .background(filled ? Theme.ink : onPanel ? Theme.background : Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

extension Filament {
    var colorName: String { color.isEmpty ? "Color not known" : color }
    var fullLine: String { [brand, line].filter { !$0.isEmpty }.joined(separator: " ") }
}

func rolls(_ count: Int) -> String { count == 1 ? "1 roll" : "\(count) rolls" }
