import FilamentCore
import SwiftUI

/// Asks what is being scanned and explains how to get a good result, before the camera opens.
struct ScanIntroView: View {
    var finished: (Mesh?, _ name: String) -> Void
    @State private var subject = ""
    private enum Way { case walk, turn }
    @State private var way: Way?
    @FocusState private var typing: Bool

    private var name: String { subject.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        switch way {
        case .walk: ScanView(subject: name) { finished($0, name) }
        case .turn: TurnScanView(subject: name) { finished($0, name) }
        case nil:
            NavigationStack {
                Screen(title: "Scan an object", note: "The camera sees everything, so first say what you want. You’ll confirm it on screen before the scan starts.") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What are you scanning?").font(.headline)
                        TextField("Dinosaur, mug, garden gnome", text: $subject).focused($typing).submitLabel(.done)
                            .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                    }
                    tips("Pick a good object", [
                        ("checkmark", "Solid, with a varied color or pattern."),
                        ("checkmark", "Small enough to walk all the way around."),
                        ("xmark", "Clear or shiny things, such as bottles and glasses, come out wrong. Covering them in masking tape helps."),
                        ("xmark", "Very thin parts disappear."),
                        ("xmark", "People and pets move, so they rarely work."),
                    ])
                    tips("Set it up", [
                        ("sun.max", "Use bright, soft light from all sides. Avoid a single lamp or direct sun."),
                        ("square.dashed", "Leave clear space around it, with nothing touching it."),
                        ("newspaper", "Put a plain object on something patterned, such as a newspaper."),
                    ])
                    tips("Choose how to scan", [
                        ("figure.walk", "Walk around it: best for most things. The object has to stay still."),
                        ("arrow.clockwise", "Turn it by hand: for small things on a table. Prop the phone up and turn the object about 10 degrees for each photo. Use a plain background."),
                    ])
                    tips("While you walk", [
                        ("tortoise", "Move slowly and hold the phone steady."),
                        ("viewfinder", "Keep the whole object in view."),
                        ("arrow.up.and.down", "Go around three times: level, from lower down and from above."),
                    ])
                }
                .safeAreaInset(edge: .bottom) {
                    if !typing {
                        VStack(spacing: 8) {
                            if name.isEmpty { Text("Name the object to continue.").note() }
                            HStack(spacing: 12) {
                                Button("Walk around it") { way = .walk }.buttonStyle(WideButton(filled: true))
                                Button("Turn it by hand") { way = .turn }.buttonStyle(WideButton())
                            }.disabled(name.isEmpty)
                        }
                            .padding(.horizontal, 20).padding(.vertical, 12).background(Theme.background)
                    }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finished(nil, "") } } }
            }
        }
    }

    private func tips(_ title: String, _ items: [(icon: String, text: String)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title)
            ForEach(items, id: \.text) { item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: item.icon).font(.body.weight(.semibold)).frame(width: 24).accessibilityHidden(true)
                    Text(item.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
