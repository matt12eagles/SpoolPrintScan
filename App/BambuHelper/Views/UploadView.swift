import FilamentCore
import SwiftUI
import UIKit

/// What the upload page needs to know about the model.
struct UploadModel {
    var name: String
    var size: SIMD3<Float>
    var colors: [String]
    var isScan: Bool
    var text = ""
}

/// Writes the text for MakerWorld's upload form. The person copies it over and sends the form in themselves.
struct UploadView: View {
    let model: UploadModel
    @AppStorage("printer") private var printer = ""
    @State private var about = ""
    @State private var isOwn: Bool?
    @State private var copied: String?
    @State private var copies = 0
    @Environment(\.openURL) private var openURL

    /// The screenshots start with the first question answered.
    init(model: UploadModel, isOwn: Bool? = nil) {
        self.model = model
        _isOwn = State(initialValue: isOwn)
    }

    private var made: UploadText {
        UploadText(name: model.name, size: model.size, colors: model.colors, isScan: model.isScan, text: model.text, about: about, printer: printer.isEmpty ? nil : printer)
    }

    var body: some View {
        Screen(title: "Upload to MakerWorld", note: "The app writes the text. Copy each part into the form on MakerWorld’s website.") {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading("Who designed it?")
                Picker("Who designed it?", selection: $isOwn) {
                    Text("I did").tag(Bool?.some(true))
                    Text("Someone else").tag(Bool?.some(false))
                }.pickerStyle(.segmented)
                if isOwn == false {
                    Text("Don’t upload it as a new model, not even a private one, unless its license or the designer allows that. That also goes for a scan of a figure or product you bought.").note()
                    Text("If it’s already on MakerWorld, open its page in Bambu Handy. When it has a print profile, you can print it from there and choose your own colors.").note()
                    Text("Otherwise, send it straight to your printer over Wi-Fi, or open the project in Bambu Studio on a Mac.").note()
                }
            }
            if isOwn == true { form }
        }
        .scrollDismissesKeyboard(.interactively)
        .sensoryFeedback(.success, trigger: copies)
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Say something about it")
            TextField("What is it, and what is it for?", text: $about, axis: .vertical).lineLimit(2...5)
                .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            PrinterPicker()
        }
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading("Copy into the form")
            field("Title", made.title)
            field("Description", made.description)
            if !made.tags.isEmpty { field("Tags", made.tags.joined(separator: ", ")) }
            if let category = made.category { Text("For the category, look for something like \(category.lowercased()).").note() }
        }
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Do these yourself")
            item("Upload the Bambu Studio project you saved in Files, as a print profile.")
            item("Add real photos of your print, also as the cover. Pictures from the app don’t count.")
            item("Choose a license. It decides what others may do with your model.")
            item("Only for you? Set both the model and its print profile to Private.")
            if !printer.isEmpty { item("Under printers, keep the \(printer) ticked.") }
        }
        // The full browser keeps the person signed in and lets them switch back here to copy.
        Button("Open MakerWorld in Safari") { openURL(URL(string: "https://makerworld.com/en")!) }.buttonStyle(WideButton(filled: true))
    }

    private func field(_ title: String, _ text: String) -> some View {
        Panel {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(copied == title ? "Copied" : "Copy") {
                    UIPasteboard.general.string = text
                    copied = title
                    copies += 1
                }
                .fontWeight(.semibold).accessibilityLabel(copied == title ? "\(title) copied" : "Copy the \(title.lowercased())")
            }
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func item(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "circle").font(.footnote).foregroundStyle(Theme.quiet).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The person's printer, remembered on this iPhone.
/// Says so when nobody has printed on this model with the app yet.
struct UntestedNote: View {
    var printer: String
    var body: some View {
        if Printer.all.contains(printer), !Printer.confirmed.contains(printer) {
            Text("Nobody has tried sending to a \(printer) with this app yet. It should work the same way, but watch the first print closely.\(Printer.storage(of: printer) == .stick ? " It needs a USB stick in the printer." : "")").note()
        }
    }
}

struct PrinterPicker: View {
    @AppStorage("printer") private var printer = ""
    var body: some View {
        HStack {
            Text("Your printer")
            Spacer()
            Picker("Your printer", selection: $printer) {
                Text("Not set").tag("")
                ForEach(Printer.all, id: \.self) { Text("Bambu Lab \($0)").tag($0) }
            }.tint(Theme.ink)
        }
        .padding(.horizontal, 14).padding(.vertical, 6).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}
