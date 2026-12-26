import AuthenticationServices
import FilamentCore
import SafariServices
import SwiftUI

extension Thingiverse.List {
    var title: String {
        switch self {
        case .popular: "Popular"
        case .featured: "Featured"
        case .newest: "New"
        }
    }
}

/// Searches Thingiverse, or shows its popular models, and sorts the models by how well their photos match the shelf.
struct SearchView: View {
    @Environment(Store.self) private var store
    @State var subject = ""
    /// The Print tab opens with Thingiverse's lists instead of an empty page.
    var isTab = false
    @State private var list = Thingiverse.List.popular
    @State private var search = ThingSearch()
    @State private var chosen: Set<String> = []
    @State private var addingKey = false
    @State private var signedIn = Thingiverse.saved != nil
    @State private var signingIn = false
    @State private var signInMessage: String?
    @Environment(\.webAuthenticationSession) private var browser
    @FocusState private var typing: Bool

    /// The color with the most rolls first, because it's the one to use up.
    private var shelf: [Filament] { store.ledger.shelf.filter { $0.filament.hexes.count == 1 }.sorted { $0.rolls > $1.rolls }.map(\.filament) }

    /// The colors to match with: the whole shelf, or what is in the printer.
    private var rolls: [Filament] { store.usesLoadedOnly ? store.loadedPlain : shelf }
    private var picked: [Filament] { rolls.filter { chosen.contains($0.key) } }

    private var matches: [(found: FoundThing, match: PhotoMatch)] {
        let rolls = picked.isEmpty ? self.rolls : picked
        return search.shown.map { ($0, PhotoMatch(look: $0.look, filaments: rolls)) }
    }

    var body: some View {
        Screen(title: isTab ? "Print" : "Find a model", note: "Models from Thingiverse, with the ones that suit your colors first.") {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet).accessibilityHidden(true)
                TextField("Dragon, planter, lamp", text: $subject)
                    .focused($typing).submitLabel(.search).onSubmit(start)
                    .accessibilityLabel("What do you want to make?")
                if !subject.isEmpty {
                    Button { subject = ""; if isTab, search.list == nil { search.browse(list) } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.quiet) }
                        .accessibilityLabel("Clear the search")
                }
            }
                .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            if isTab, search.list != nil, !search.needsKey {
                Picker("Models to show", selection: $list) { ForEach(Thingiverse.List.allCases, id: \.self) { Text($0.title) } }.pickerStyle(.segmented)
            }
            if !search.needsKey, signedIn {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Only models with a 3MF", isOn: Bindable(search).onlyThreeMF)
                    if search.onlyThreeMF { Text("A 3MF can hold the maker’s colors, but some have just one. An STL never has any.").note() }
                }
                .padding(.horizontal, 14).padding(.vertical, 10).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            }
            RollSource()
            if !rolls.isEmpty { rollPicker }
            if search.needsKey || !signedIn {
                Panel {
                    Text("See Thingiverse’s models here").font(.headline)
                    Text(signInMessage ?? "Sign in once with your free Thingiverse account.").note()
                    // Thingiverse has no narrower permission to ask for, and its page has no styling on a phone.
                    Text("Thingiverse’s page looks plain. Scroll down and tap Agree & Authorize App. It lists posting and editing, but this app only finds and downloads models.").note()
                    Button("Sign in with Thingiverse", action: signIn).buttonStyle(WideButton(filled: true)).disabled(signingIn)
                    Button("Use my own key instead") { addingKey = true }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
            } else if !isTab || typing {
                Button("Search", action: start).buttonStyle(WideButton(filled: true)).disabled(subject.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let message = search.message { Text(message) }
            if !search.shown.isEmpty { results }
            else if search.onlyThreeMF, !search.found.isEmpty, search.status == nil, search.message == nil {
                Text("None of these \(search.found.count) models come with a 3MF. Try another word, or color a model yourself: open it with Edit it first, then use Tap to paint.")
            }
            if let status = search.status { HStack(spacing: 12) { ProgressView(); Text(status) } }
            if search.hasMore, search.status == nil { Button("Show more") { search.more() }.buttonStyle(WideButton()) }
            if isTab, search.message != nil, search.found.isEmpty, search.list != nil { Button("Try again") { search.browse(list) }.buttonStyle(WideButton()) }
            if isTab, !shelf.isEmpty { NavigationLink("Color ideas from your shelf") { IdeaListView() }.font(.subheadline.weight(.semibold)) }
        }
        .scrollDismissesKeyboard(.immediately)
        .sheet(isPresented: $addingKey) { ThingiverseKeyView(added: show) }
        .onChange(of: search.found.count) { _, count in
            // Only a search says what the person wants to make.
            guard count > 0, search.list == nil else { return }
            let rolls = shelf
            store.rememberSearch(search.words, wanted: rolls.isEmpty ? [] : search.found.compactMap { PhotoMatch(look: $0.look, filaments: rolls).wanted() })
        }
        .onChange(of: list) { _, list in search.browse(list) }
        .onAppear {
            // The person can sign out on the About page.
            signedIn = Thingiverse.saved != nil
            if !signedIn { search.clear() }
        }
        .task {
            guard search.found.isEmpty, search.status == nil, Thingiverse.saved != nil else { return }
            if !subject.isEmpty { start() } else if isTab { search.browse(list) }
        }
    }

    private func start() {
        typing = false
        search.start(subject)
    }

    /// Goes on with what the person came for.
    private func show() {
        signedIn = true
        if !subject.isEmpty { start() } else if isTab { search.browse(list) }
    }

    private func signIn() {
        signingIn = true
        signInMessage = nil
        Task {
            defer { signingIn = false }
            do { if try await ThingiverseSignIn.start(with: browser) { show() } }
            catch { signInMessage = ThingSearch.words(for: error) }
        }
    }

    private var rollPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(picked.isEmpty ? "Matching \(store.usesLoadedOnly ? "the rolls in your printer" : "your whole shelf"). Tap colors to use only those." : "Matching \(picked.count == 1 ? "1 color" : "\(picked.count) colors") you picked.").note()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(rolls, id: \.key) { roll in
                        let on = chosen.contains(roll.key)
                        Button { if on { chosen.remove(roll.key) } else { chosen.insert(roll.key) } } label: {
                            ColorDot(hex: roll.hexes[0], size: 34).padding(4)
                                .overlay(Circle().stroke(on ? Theme.ink : .clear, lineWidth: 2)).padding(2)
                        }
                        .accessibilityLabel("\(roll.color), \(roll.fullLine)")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            if !picked.isEmpty { Button(store.usesLoadedOnly ? "Use every roll in my printer" : "Use my whole shelf") { chosen = [] }.font(.subheadline.weight(.semibold)) }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Colors are guesses from the photos.").note()
            section("Looks like your colors", .yours)
            section("Print in any color", .anyColor)
            section("One color short", .oneShort)
            section("Other colors", .other)
        }
    }

    @ViewBuilder private func section(_ title: String, _ fit: PhotoMatch.Fit) -> some View {
        let items = matches.filter { $0.match.fit == fit }.sorted { fit != .other && $0.match.difference < $1.match.difference }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 16) {
                    ForEach(items, id: \.found.id) { item in
                        NavigationLink { ThingView(found: item.found, match: item.match) } label: { card(item.found, item.match) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func fitLabel(_ match: PhotoMatch) -> (text: String, icon: String) {
        switch match.fit {
        case .yours: (store.usesLoadedOnly ? "Colors are in your printer" : "You have the colors", "checkmark.circle.fill")
        case .anyColor: (match.suggestion.map { "Any color, like \($0.color)" } ?? "Any color", "checkmark.circle.fill")
        case .oneShort: (match.wanted().map { "Needs \($0.color)" } ?? "Needs 1 more color", "plus.circle")
        case .other:
            if rolls.isEmpty { ("Fill your shelf to compare", "circle") }
            else if match.pairs.isEmpty { ("Colors not clear", "questionmark.circle") }
            else { ("Needs \(match.pairs.filter { !$0.isClose }.count) more colors", "circle.dashed") }
        }
    }

    private func card(_ found: FoundThing, _ match: PhotoMatch) -> some View {
        let label = fitLabel(match)
        return VStack(alignment: .leading, spacing: 6) {
            ThingPhoto(photo: found.photo).aspectRatio(4 / 3, contentMode: .fit)
            Label(label.text, systemImage: label.icon).font(.footnote.weight(.semibold)).lineLimit(2)
            // A preview is always the same blue, so its color isn't shown.
            if !found.look.isPreview, !found.look.colors.isEmpty {
                HStack(spacing: 4) { ForEach(found.look.colors, id: \.hex) { ColorDot(hex: $0.hex, size: 14) } }.accessibilityHidden(true)
            }
            Text(found.thing.name).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text("by \(found.thing.maker)").font(.footnote).foregroundStyle(Theme.quiet).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct ColorDot: View {
    var hex: String
    var size: CGFloat
    var body: some View {
        Circle().fill(Color(hex: hex)).overlay(Circle().strokeBorder(Theme.ink.opacity(0.2))).frame(width: size, height: size)
    }
}

private struct ThingPhoto: View {
    var photo: UIImage?
    var body: some View {
        Color(hex: "#D5DCDF")
            .overlay {
                if let photo { Image(uiImage: photo).resizable().scaledToFill() }
                else { Text("No photo").note() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}

/// One Thingiverse model: which rolls to print it in, its license and its files.
struct ThingView: View {
    let found: FoundThing
    let match: PhotoMatch
    @Environment(Store.self) private var store
    @State private var details: ThingDetails?
    @State private var message: String?
    @State private var opening: Int?
    @State private var printing: Ready?
    @State private var sending: Ready?
    @AppStorage("printer") private var printer = ""
    @State private var showsPage = false

    /// A downloaded project with several plates, waiting for the person to choose one.
    private struct Plates { var data: Data, file: ThingFile, details: ThingDetails, send: Bool, list: [(number: Int, name: String)] }
    @State private var plates: Plates?

    /// A downloaded model in the rolls it prints in.
    private struct Ready { var edit: ModelEdit, parts: [ModelPart] }

    var body: some View {
        Screen(title: found.thing.name, note: "By \(found.thing.maker) on Thingiverse") {
            ThingPhoto(photo: found.photo).aspectRatio(4 / 3, contentMode: .fit)
            if match.fit == .anyColor {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Print it in any color")
                    if let roll = match.suggestion { FilamentRow(filament: roll, note: found.look.isPreview ? "A roll you have plenty of" : "A roll you have that suits it") }
                    Text(found.look.isPreview ? "The picture is drawn from the model file, so its blue isn’t the maker’s choice." : "The model looks like it has one color.").note()
                }
            } else if !match.pairs.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Your rolls for this look")
                    ForEach(match.pairs, id: \.self) { pair in
                        HStack(spacing: 12) {
                            ColorDot(hex: pair.color.hex, size: 26)
                            Image(systemName: "arrow.right").foregroundStyle(Theme.quiet)
                            FilamentRow(filament: pair.filament, note: pair.isClose ? pair.filament.fullLine : "The closest you have, but not a good match")
                        }
                    }
                    Text("These are guesses from the photo, not from the file. An STL prints in one color, unless you choose “Edit it first” and color it from the photo. A multicolor 3MF brings its own, and the app matches them to your rolls.").note()
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Files")
                if let details {
                    Text(details.license.isEmpty ? "Thingiverse doesn’t give a license for this model." : "License: \(details.license)").note()
                    if !details.mayChange { Text("The license doesn’t allow changes, so the app only sends the original to your printer.").note() }
                    if details.files.isEmpty { Text("There are no STL or 3MF files. Look on its Thingiverse page.") }
                    ForEach(details.files.sorted { Self.isThreeMF($0) && !Self.isThreeMF($1) }) { file in
                        Panel {
                            Text(file.name).font(.headline).multilineTextAlignment(.leading)
                            if file.bytes > 0 { Text(Int64(file.bytes).formatted(.byteCount(style: .file))).note() }
                            if opening == file.id { HStack(spacing: 12) { ProgressView(); Text("Getting the file") }.frame(minHeight: 48) }
                            else {
                                Button(Printer.all.contains(printer) ? "Send to my \(printer)" : "Send to my printer") { open(file, details, send: true) }.buttonStyle(WideButton(filled: true))
                                Button(details.mayChange ? "Edit it first" : "Other ways to print") { open(file, details) }.buttonStyle(WideButton(onPanel: true))
                            }
                        }
                        .disabled(opening != nil)
                    }
                } else if message == nil { HStack(spacing: 12) { ProgressView(); Text("Getting the files") } }
                if let message { Text(message) }
            }
            Button("Open on Thingiverse") { showsPage = true }.buttonStyle(WideButton())
        }
        .sheet(isPresented: $showsPage) { SafariView(url: found.thing.page).ignoresSafeArea() }
        .navigationDestination(isPresented: Binding(get: { printing != nil }, set: { if !$0 { printing = nil } })) {
            if let printing {
                PrintView(name: printing.edit.name, parts: printing.parts, credit: printing.edit.credit)
            }
        }
        .navigationDestination(isPresented: Binding(get: { sending != nil }, set: { if !$0 { sending = nil } })) {
            if let sending {
                SendView(name: sending.edit.name, parts: sending.parts, startsAtOnce: true)
            }
        }
        .confirmationDialog("Choose a plate", isPresented: Binding(get: { plates != nil }, set: { if !$0 { plates = nil } }), titleVisibility: .visible, presenting: plates) { found in
            ForEach(found.list, id: \.number) { plate in Button(plate.name) { open(found.file, found.details, send: found.send, data: found.data, plate: plate.number) } }
        } message: { _ in Text("This file has several plates. They print one at a time.") }
        .task { await store.refreshRolls() }
        .task {
            guard details == nil, let site = Thingiverse.saved else { return }
            do { details = try await site.details(of: found.thing) } catch { if !Task.isCancelled { message = ThingSearch.words(for: error) } }
        }
    }

    private static func isThreeMF(_ file: ThingFile) -> Bool { file.name.lowercased().hasSuffix("3mf") }

    /// The roll for the biggest color in the photo.
    private var roll: Filament { match.suggestion ?? match.pairs.first?.filament ?? ColorCatalog.bambu.entry(code: "10100")!.filament }

    private func open(_ file: ThingFile, _ details: ThingDetails, send: Bool = false, data known: Data? = nil, plate: Int? = nil) {
        guard let site = Thingiverse.saved else { return }
        opening = file.id
        message = nil
        Task {
            defer { opening = nil }
            do {
                let data = if let known { known } else { try await site.download(file) }
                let isThreeMF = file.name.lowercased().hasSuffix("3mf")
                if isThreeMF, plate == nil {
                    let list = try await Task.detached(priority: .userInitiated) { try ThreeMF.plates(in: data) }.value
                    if !list.isEmpty { plates = Plates(data: data, file: file, details: details, send: send, list: list); return }
                }
                let title = (file.name as NSString).deletingPathExtension, name = plate.map { "\(title) plate \($0)" } ?? title
                let rolls = EditView.colors(on: store), loaded = EditView.loaded(on: store), plain = roll
                var ready = try await Task.detached(priority: .userInitiated) {
                    let model = isThreeMF ? try ThreeMF.load(data, plate: plate) : (mesh: try STL.read(data), colors: nil)
                    let edit = ModelEdit(name: name, mesh: model.mesh, colors: model.colors)
                    return Ready(edit: edit, parts: edit.parts(from: rolls, loaded: loaded, plain: plain))
                }.value
                if !send, details.mayChange { ready.edit.photos = (try? await site.pictures(of: found.thing)) ?? found.thing.photo.map { [$0] } ?? [] }
                ready.edit.credit = "“\(found.thing.name)” by \(found.thing.maker) on Thingiverse. License: \(details.license.isEmpty ? "not given" : details.license)."
                if send { sending = ready } else if details.mayChange { store.edit(ready.edit) } else { printing = ready }
            } catch ModelFileError.tooLarge { message = "That model is too large to open on an iPhone." }
            catch is ModelFileError { message = "There is no 3D shape the app can read in that file. Try another one." }
            catch { message = ThingSearch.words(for: error) }
        }
    }
}

/// Asks for the person's own Thingiverse key and tries it before saving.
struct ThingiverseKeyView: View {
    var added: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var checking = false
    @State private var message: String?
    @State private var showsPage = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Open Thingiverse") { showsPage = true }
                } header: { Text("1. Create the key") } footer: {
                    Text("Sign in, accept the terms and create an app. Choose Mobile, and name it anything you like. Then copy its App Token. The Client Secret is something else and won’t work.")
                }
                Section {
                    HStack {
                        SecureField("App Token", text: $key)
                        PasteButton(payloadType: String.self) { copied in
                            if let first = copied.first { Task { @MainActor in key = first } }
                        }.labelStyle(.titleOnly)
                    }
                } header: { Text("2. Paste it here") }
                Section {
                    Button(checking ? "Checking" : "Save the key", action: save).disabled(checking || trimmed.isEmpty)
                } footer: {
                    Text(message ?? "The key is kept in this iPhone’s keychain and is only sent to Thingiverse.")
                }
            }
            .scrollContentBackground(.hidden).background(Theme.background)
            .navigationTitle("Thingiverse key").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $showsPage) { SafariView(url: URL(string: "https://www.thingiverse.com/apps/create")!).ignoresSafeArea() }
        }
    }

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        checking = true
        message = nil
        Task {
            defer { checking = false }
            do {
                _ = try await Thingiverse.live(key: trimmed).search("cube")
                try Keychain.set(trimmed, for: Thingiverse.keychainName)
                dismiss()
                added()
            } catch ThingiverseError.badKey { message = "Thingiverse didn’t accept the key. Copy the App Token again." }
            catch { message = ThingSearch.words(for: error) }
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
