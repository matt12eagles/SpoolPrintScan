import FilamentCore
import SwiftUI
import UIKit

/// Writes down what a person ran into, for them to send. The app sends nothing by itself.
struct FeedbackView: View {
    private enum Kind: String, CaseIterable { case works = "It printed well", problem = "Something went wrong", idea = "I have an idea" }

    /// Turn on once the source code is public. Nobody else can open its page before that.
    private static let isPublic = true

    @Environment(\.dismiss) private var dismiss
    @AppStorage("printer") private var printer = ""
    @State private var kind = Kind.problem
    @State private var words = ""

    private var device: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "", build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return "SpoolPrintScan \(version) (\(build)), iOS \(UIDevice.current.systemVersion)"
    }

    private var message: String {
        [kind.rawValue, words.trimmingCharacters(in: .whitespacesAndNewlines), "Printer: \(printer.isEmpty ? "not set" : "Bambu Lab \(printer)")", device].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A new report on the source code's page, already filled in. The person still has to post it there.
    private var report: URL? {
        guard Self.isPublic, var parts = URLComponents(url: AboutView.source.appending(path: "issues/new"), resolvingAgainstBaseURL: false) else { return nil }
        parts.queryItems = [URLQueryItem(name: "title", value: kind.rawValue), URLQueryItem(name: "body", value: message)]
        return parts.url
    }

    var body: some View {
        NavigationStack {
            Screen(title: "Send feedback", note: "Tell us how it went, above all on a printer nobody has tried yet.") {
                PrinterPicker()
                Picker("What happened", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline).labelsHidden()
                TextField("What did you do, and what happened?", text: $words, axis: .vertical).lineLimit(5...12)
                    .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeading("What you’ll send")
                    Text(message).note().textSelection(.enabled)
                }
                if let report {
                    Link("Post it on GitHub", destination: report).buttonStyle(WideButton(filled: true))
                    Text("Everyone can read what is posted there, and you need a free GitHub account.").note()
                    ShareLink(item: message, subject: Text("SpoolPrintScan feedback")) { Text("Share it another way") }.buttonStyle(WideButton())
                } else {
                    ShareLink(item: message, subject: Text("SpoolPrintScan feedback")) { Text("Send") }.buttonStyle(WideButton(filled: true))
                    Text("Send it to the person who gave you this app.").note()
                }
                Text("Only the text above is sent. Your access code, Wi-Fi, email accounts and models are never part of it.").note()
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}
