import FilamentCore
import SwiftUI

/// Who makes the app, what it does with your data, and the licenses of what is inside.
struct AboutView: View {
    /// Where people get the source code, which the engine's license asks for. It has to be public before anyone else gets the app.
    static let source = URL(string: "https://github.com/matt12eagles/SpoolPrintScan")!

    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var askingToForget = false
    @State private var forgot = false
    @State private var writing = false
    @State private var signedIn = Features.thingiverseSearch && Keychain.get(Thingiverse.keychainName) != nil

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "Version \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }

    var body: some View {
        NavigationStack {
            Screen(title: "About", note: "\(version), made by matt12eagles.") {
                Text("An independent app. It isn’t made, supported or approved by Bambu Lab, Thingiverse, Google or Apple.").fixedSize(horizontal: false, vertical: true)
                Button("Send feedback") { writing = true }.buttonStyle(WideButton(filled: true))
                privacy
                if signedIn {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeading("Thingiverse")
                        Button("Sign out of Thingiverse") { Keychain.remove(Thingiverse.keychainName); signedIn = false }.buttonStyle(WideButton())
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Remove saved passwords")
                    Text("Removes your mailboxes and their app passwords\(Features.thingiverseSearch ? ", the printer’s access code and the Thingiverse sign-in" : " and the printer’s access code") from this iPhone. Your colors stay. Do this before you delete the app, because iOS can keep passwords after an app is gone.").note()
                    Button("Remove saved passwords", role: .destructive) { askingToForget = true }.buttonStyle(WideButton()).disabled(store.scanStatus != nil)
                    if forgot { Text("Removed. You can also cancel the app passwords in your Google or Apple account.").note() }
                }
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Open source")
                    Text("The app slices with Bambu Studio’s engine, which is based on PrusaSlicer and Slic3r. All of the app’s code is under the GNU Affero General Public License, version 3, and comes without any warranty.").note()
                    Link("Get the source code", destination: Self.source).buttonStyle(WideButton())
                    NavigationLink("Read the licenses") { LicensesView() }.buttonStyle(WideButton())
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $writing) { FeedbackView() }
            .confirmationDialog("Remove all saved passwords?", isPresented: $askingToForget, titleVisibility: .visible) {
                Button("Remove", role: .destructive, action: forget)
            } message: { Text(Features.thingiverseSearch ? "You’ll need to connect your mailboxes, printer and Thingiverse again to use them." : "You’ll need to connect your mailboxes and printer again to use them.") }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading("Privacy")
            Text("We don’t collect anything. The app has no account, no ads and no tracking, and we run no server.").fixedSize(horizontal: false, vertical: true)
            Text("Mail: the app connects straight to Gmail or iCloud Mail, searches for filament orders and reads them on this iPhone. It keeps the brand, color, material, quantity, shop, order number, date and delivery status.").note()
            Text("Printer: models, the access code and the status go only between this iPhone and your printer, over your Wi-Fi.").note()
            if Features.thingiverseSearch { Text("Thingiverse: when you look for models, your search words, your sign-in and your internet address go to Thingiverse. You sign in on Thingiverse’s own page, so the app never sees your password. Its own privacy policy applies.").note() }
            else { Text("Websites: pages the app opens in Safari, such as Thingiverse, have their own privacy policies.").note() }
            Text("Camera: scans and labels are worked out on this iPhone. Photos of your last 3 scans stay in the app until newer ones replace them.").note()
            Text("Pictures: a picture you choose for coloring a model is only used on this iPhone.").note()
            Text("Your colors are part of your iPhone’s backup, if you make one. Passwords are not copied to another device. To delete everything else, delete the app.").note()
        }
    }

    private func forget() {
        for account in store.accounts { store.disconnect(account) }
        SavedPrinter.remove()
        Keychain.remove(Thingiverse.keychainName)
        signedIn = false
        forgot = true
    }
}

/// The license texts, put together by Art/licenses.py.
private struct LicensesView: View {
    @State private var parts: [String] = []

    var body: some View {
        ScrollView {
            // In pieces, because one text of this length is slow to lay out.
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(parts.indices, id: \.self) { Text(parts[$0]).font(.footnote).textSelection(.enabled) }
            }
            .padding(20)
        }
        .background(Theme.background)
        .navigationTitle("Licenses").navigationBarTitleDisplayMode(.inline)
        .task {
            guard parts.isEmpty, let file = Bundle.main.url(forResource: "Licenses", withExtension: "txt"), let text = try? String(contentsOf: file, encoding: .utf8) else { return }
            parts = text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        }
    }
}
