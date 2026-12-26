import FilamentCore
import SwiftUI

struct MailboxesView: View {
    @Environment(Store.self) private var store
    @State private var adding: MailProvider?
    @State private var answering: OrderQuestion?

    var body: some View {
        @Bindable var store = store
        Screen(title: "Mailboxes", note: "Finds filament orders in your email and puts the colors on your shelf.") {
            if !store.accounts.isEmpty { scanControls }
            questions
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(store.accounts.isEmpty ? "Connect a mailbox" : "Connected")
                ForEach(store.accounts) { account in
                    Panel {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.provider.name).font(.headline)
                                Text(account.address).note()
                                Text(account.lastScan.map { "Scanned \($0.formatted(.relative(presentation: .named)))" } ?? "Not scanned yet").note()
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { store.disconnect(account) }.disabled(store.scanStatus != nil)
                        }
                    }
                }
                ForEach(MailProvider.allCases, id: \.self) { provider in
                    Button("Add \(provider.name)") { adding = provider }.buttonStyle(WideButton())
                }
                Text("Apps can’t read the Mail app itself, so connect the accounts you use in it.").note()
            }
            VStack(alignment: .leading, spacing: 6) {
                SectionHeading("What it looks at")
                Text("It searches for order emails from Bambu Lab and Amazon, and for orders from other shops that mention filament. It reads them on this iPhone and never changes or deletes email.").note()
                Text("It keeps the brand, color, material, quantity, shop, order number, date and delivery status. Nothing is sent to us.").note()
            }
        }
        .sheet(item: $adding) { AddMailboxView(provider: $0) }
        .sheet(item: $store.review) { ReviewView(review: $0) }
        .sheet(item: $answering) { AddRollView(answering: $0) }
    }

    @ViewBuilder private var scanControls: some View {
        if let status = store.scanStatus {
            Panel {
                HStack(spacing: 12) { ProgressView(); Text(status) }
                Button("Stop scanning") { store.stopScan() }
            }
        } else {
            Button("Scan for orders") { store.startScan() }.buttonStyle(WideButton(filled: true))
        }
    }

    @ViewBuilder private var questions: some View {
        if !store.ledger.questions.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Was this filament?")
                ForEach(store.ledger.questions) { question in
                    Panel {
                        Text("\(question.store), \(question.date.formatted(date: .long, time: .omitted))").font(.headline)
                        Text("The email only says “\(question.text)”. Your \(question.store) order history shows what it was.").note()
                        HStack {
                            Button("Yes, add it") { answering = question }.buttonStyle(WideButton(filled: true))
                            Button("No, skip it") { store.change { $0.settle(question) } }.buttonStyle(WideButton(onPanel: true))
                        }
                    }
                }
            }
        }
    }
}

extension MailProvider: @retroactive Identifiable { public var id: String { rawValue } }

struct AddMailboxView: View {
    let provider: MailProvider
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var password = ""
    @State private var failure: String?
    @State private var connecting = false

    private var ready: String? { provider.appPassword(from: password) }

    private var progress: String {
        let letters = MailProvider.passwordLetters(in: password)
        if !letters.allSatisfy({ $0.isASCII && $0.isLetter }) { return "App passwords have letters only. Your normal password won’t work here." }
        return "\(letters.count) of 16 letters. Copy the whole password from the page above."
    }

    private var passwordPage: URL {
        URL(string: provider == .gmail ? "https://myaccount.google.com/apppasswords" : "https://account.apple.com/account/manage")!
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Link(provider == .gmail ? "Open Google app passwords" : "Open your Apple Account", destination: passwordPage)
                } header: { Text("1. Make a password for this app") } footer: {
                    Text(provider == .gmail
                        ? "Name it SpoolPrintScan and copy the 16 letters. Google only offers this when 2-Step Verification is on."
                        : "Choose App-Specific Passwords, add one named SpoolPrintScan, and copy it.")
                }
                Section("2. Enter it here") {
                    TextField(provider == .gmail ? "Gmail address" : "iCloud Mail address", text: $address)
                        .textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        SecureField("16-letter app password", text: $password)
                        PasteButton(payloadType: String.self) { copied in
                            if let first = copied.first { Task { @MainActor in password = first } }
                        }
                        .labelStyle(.titleOnly)
                    }
                    if ready != nil { Label("Password looks right", systemImage: "checkmark") }
                    else if !password.isEmpty { Text(progress).foregroundStyle(Theme.quiet) }
                }
                if let failure { Section { Text(failure).foregroundStyle(.red) } }
                Section {
                    Button { connect() } label: {
                        HStack { Text(connecting ? "Connecting" : "Connect"); if connecting { Spacer(); ProgressView() } }
                    }
                    .disabled(connecting || ready == nil || !address.contains("@"))
                } footer: {
                    Text("The password is kept in this iPhone’s keychain. It would allow full access to your mail, but SpoolPrintScan only searches and reads. You can cancel it at any time on the same page.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .interactiveDismissDisabled(connecting)
        }
    }

    private func connect() {
        guard let password = ready else { return }
        connecting = true
        failure = nil
        Task {
            do {
                try await store.connect(provider, address: address, password: password)
                dismiss()
            } catch { failure = error.mailMessage(for: provider) }
            connecting = false
        }
    }
}

struct ReviewView: View {
    let review: ScanReview
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var rejected: Set<String> = []

    var body: some View {
        let kept = review.added.filter { !rejected.contains($0.id) }.reduce(0) { $0 + $1.quantity }
        NavigationStack {
            List {
                ForEach(review.failures, id: \.self) { Text($0).foregroundStyle(.red) }
                if review.added.isEmpty {
                    Text(review.scanned.isEmpty ? "No mailbox could be scanned." : "No new filament orders found. Delivery updates for your orders are included.")
                } else {
                    Section {
                        ForEach(review.added) { purchase in
                            Toggle(isOn: Binding(get: { !rejected.contains(purchase.id) }, set: { if $0 { rejected.remove(purchase.id) } else { rejected.insert(purchase.id) } })) {
                                HStack(spacing: 14) {
                                    SpoolView(filament: purchase.filament, width: 30)
                                    VStack(alignment: .leading) {
                                        Text(purchase.filament.colorName).font(.body.weight(.semibold))
                                        Text("\(purchase.filament.fullLine), \(rolls(purchase.quantity))").note()
                                        Text("\(purchase.store), \(purchase.date.formatted(date: .abbreviated, time: .omitted))").note()
                                    }
                                }
                            }
                        }
                    } footer: { Text("Turn off anything that isn’t filament you ordered. Later scans will leave it out too.") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Scan results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Discard") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button(review.added.isEmpty ? "Done" : "Add \(rolls(kept))") { store.accept(review, without: rejected) }
                    .buttonStyle(WideButton(filled: true)).padding(20).background(Theme.background)
            }
        }
    }
}
