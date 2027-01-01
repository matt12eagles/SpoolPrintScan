import FilamentCore
import Foundation
import Observation
import SwiftUI

struct MailAccount: Codable, Identifiable, Hashable {
    var provider: MailProvider
    var address: String
    var lastScan: Date?
    var id: String { "\(provider.rawValue):\(address.lowercased())" }
}

/// Results of a scan, waiting for the person to look them over.
struct ScanReview: Identifiable {
    let id = UUID()
    /// The ledger as it will be once the scan is accepted.
    var ledger: Ledger
    var added: [Purchase]
    var scanned: [MailAccount]
    var failures: [String]
}

@MainActor @Observable
final class Store {
    private(set) var ledger: Ledger
    private(set) var accounts: [MailAccount]
    private(set) var scanStatus: String?
    var review: ScanReview?
    var tab = AppTab.home
    /// What is open in the Colors tab.
    var colorsPath = NavigationPath()
    /// Set to open the scanner in the Scan tab.
    var wantsScan = false

    func openMailboxes() {
        colorsPath = NavigationPath([ColorsPage.mailboxes])
        tab = .colors
    }

    func scanObject() {
        wantsScan = true
        tab = .scan
    }

    /// The model open in the Edit tab.
    var model: ModelEdit?
    /// The scan that `model` is the first model of.
    private(set) var modelScan: ScanLibrary.Scan?
    private(set) var openingModel = false
    var problem = ""
    var showsProblem = false

    private struct Saved: Codable {
        var ledger = Ledger()
        var accounts: [MailAccount] = []
    }

    private let file: URL
    /// Colors that were missing in searches. Kept apart from the shelf, so clearing it can't touch that.
    private(set) var searches: SearchHistory
    private var searchFile: URL { file.deletingLastPathComponent().appending(path: file.deletingPathExtension().lastPathComponent + "-searches.json") }

    func rememberSearch(_ words: String, wanted: [Filament]) {
        searches.record(words, wanted: wanted)
        try? JSONEncoder().encode(searches).write(to: searchFile, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    /// Colors that would suit a scan better than any roll on the shelf, by the scan's name.
    private(set) var scanColors: SearchHistory
    private var scanColorFile: URL { file.deletingLastPathComponent().appending(path: file.deletingPathExtension().lastPathComponent + "-scan-colors.json") }

    func rememberScan(_ name: String, wanted: [Filament]) {
        scanColors.record(name, wanted: wanted)
        try? JSONEncoder().encode(scanColors).write(to: scanColorFile, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    // MARK: Loaded rolls

    /// What is in the printer, read from it or set by hand.
    private struct SavedRolls: Codable { var rolls: LoadedRolls, date: Date?, byHand: Bool }
    private static let rollsSetting = "loadedRolls"
    private var savedRolls = UserDefaults.standard.data(forKey: Store.rollsSetting).flatMap { try? JSONDecoder().decode(SavedRolls.self, from: $0) } {
        didSet { UserDefaults.standard.set(savedRolls.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.rollsSetting) }
    }
    private(set) var readingRolls = false
    private(set) var rollsProblem: String?
    /// When the printer was last asked, whether it answered or not.
    private var rollsAsked: Date?

    var loadedRolls: LoadedRolls? { savedRolls?.rolls }
    var rollsReadAt: Date? { savedRolls?.date }
    var rollsAreByHand: Bool { savedRolls?.byHand ?? false }
    var loadedFilaments: [(slot: LoadedRolls.Slot, filament: Filament)] { savedRolls?.rolls.filaments(shelf: ledger.shelf.map(\.filament)) ?? [] }

    /// The person wants to see and use only what is in the printer.
    var wantsLoadedOnly = UserDefaults.standard.bool(forKey: "loadedOnly") { didSet { UserDefaults.standard.set(wantsLoadedOnly, forKey: "loadedOnly") } }
    /// The rolls of one color that are in the printer. Models can only be matched to these.
    var loadedPlain: [Filament] {
        loadedFilaments.map(\.filament).filter { $0.hexes.count == 1 }.reduce(into: []) { all, next in if !all.contains(where: { $0.key == next.key }) { all.append(next) } }
    }
    var usesLoadedOnly: Bool { wantsLoadedOnly && !loadedPlain.isEmpty }

    /// Asks the printer, unless it was asked in the last five minutes or the person sets the rolls by hand.
    func refreshRolls() async {
        guard !rollsAreByHand, SavedPrinter.address != nil else { return }
        if let last = [rollsAsked, rollsReadAt].compactMap({ $0 }).max(), last.timeIntervalSinceNow > -300 { return }
        await readRolls()
    }

    func readRolls() async {
        guard !readingRolls, let printer = SavedPrinter.address, let code = SavedPrinter.code else { return }
        readingRolls = true
        rollsProblem = nil
        rollsAsked = .now
        defer { readingRolls = false }
        do {
            let answer = try await PrinterLink.loaded(in: printer, code: code)
            if answer.printer != printer, SavedPrinter.address == printer { try? SavedPrinter.save(answer.printer, code: code) }
            var rolls = answer.rolls
            // A name the person gave stays while the same roll is in the slot.
            for at in rolls.slots.indices {
                guard !rollsAreByHand, let old = loadedRolls?.slots.first(where: { $0.id == rolls.slots[at].id }),
                      old.material == rolls.slots[at].material, old.hexes == rolls.slots[at].hexes else { continue }
                rolls.slots[at].chosen = old.chosen
            }
            savedRolls = SavedRolls(rolls: rolls, date: .now, byHand: false)
        } catch is CancellationError {}
        catch { rollsProblem = Self.rollWords(for: error) }
    }

    /// Nil empties the slot.
    func setRoll(_ filament: Filament?, in id: LoadedRolls.Slot.ID) {
        guard var saved = savedRolls, let at = saved.rolls.slots.firstIndex(where: { $0.id == id }) else { return }
        saved.rolls.slots[at].chosen = filament
        if filament == nil { saved.rolls.slots[at].hexes = []; saved.rolls.slots[at].material = "" }
        savedRolls = saved
    }

    /// Starts with empty slots, or adds and removes AMS units while keeping the rest.
    func setRollsByHand(units: Int) {
        let old = savedRolls?.rolls.slots ?? []
        var rolls = LoadedRolls.empty(units: units)
        for at in rolls.slots.indices { if let known = old.first(where: { $0.id == rolls.slots[at].id }) { rolls.slots[at] = known } }
        rollsProblem = nil
        savedRolls = SavedRolls(rolls: rolls, date: nil, byHand: true)
    }

    private static func rollWords(for error: Error) -> String {
        switch error as? PrinterLinkError {
        case .unreachable: "Your printer didn’t answer. Check that it’s on and that this iPhone is on the same Wi-Fi."
        case .badCode: "The printer refused the access code. It may have changed on the printer."
        case .changed: "A different printer answered at that address. Set your printer up again."
        default: "Your printer didn’t say what is loaded. You can set the rolls yourself."
        }
    }

    func clearSearches() {
        scanColors = SearchHistory()
        try? FileManager.default.removeItem(at: scanColorFile)
        searches = SearchHistory()
        try? FileManager.default.removeItem(at: searchFile)
    }

    private var scan: Task<Void, Never>?

    init(file: URL) {
        self.file = file
        func kept(_ kind: String) -> SearchHistory {
            let place = file.deletingLastPathComponent().appending(path: file.deletingPathExtension().lastPathComponent + "-\(kind).json")
            return (try? Data(contentsOf: place)).flatMap { try? JSONDecoder().decode(SearchHistory.self, from: $0) } ?? SearchHistory()
        }
        searches = kept("searches")
        scanColors = kept("scan-colors")
        var saved = Saved()
        var unreadable = false
        if let data = try? Data(contentsOf: file) {
            if let decoded = try? JSONDecoder().decode(Saved.self, from: data) { saved = decoded }
            else {
                // Keep the file, so nothing is lost if a later version can read it.
                unreadable = true
                try? FileManager.default.copyItem(at: file, to: file.deletingPathExtension().appendingPathExtension("\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
        ledger = saved.ledger
        accounts = saved.accounts
        if unreadable { report("Your saved shelf couldn’t be read, so the app started with an empty one. The old file was kept.") }
    }

    static func launch() -> Store {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if DEBUG
        // Automated screenshots open a chosen tab with a sample inventory.
        let environment = ProcessInfo.processInfo.environment
        if let sample = environment["SAMPLE_INVENTORY"] {
            let store = Store(file: URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json"))
            store.importInventory(from: URL(filePath: sample))
            let wanted = ["10501", "10202"].compactMap { ColorCatalog.bambu.entry(code: $0)?.filament }
            store.rememberSearch("dragon", wanted: Array(repeating: wanted[0], count: 9) + wanted.dropFirst())
            store.rememberSearch("frog", wanted: Array(repeating: wanted[0], count: 5))
            store.tab = environment["START_TAB"].flatMap(AppTab.init) ?? .home
            if let page = environment["START_PAGE"].flatMap(ColorsPage.init) { store.colorsPath = NavigationPath([page]) }
            return store
        }
        #endif
        return Store(file: folder.appending(path: "shelf.json"))
    }

    func report(_ message: String) {
        problem = message
        showsProblem = true
    }

    private func save() {
        do { try JSONEncoder().encode(Saved(ledger: ledger, accounts: accounts)).write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen]) }
        catch { report("Your shelf couldn’t be saved: \(error.localizedDescription)") }
    }

    /// Every change to the shelf goes through here, so it is always saved.
    func change(_ edit: (inout Ledger) -> Void) {
        edit(&ledger)
        save()
    }

    /// Returns the number of rolls added, or nil when the file could not be read.
    @discardableResult
    func importInventory(from url: URL) -> Int? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            var next = ledger
            let rolls = try next.importInventory(Data(contentsOf: url))
            ledger = next
            save()
            return rolls
        } catch {
            report("That file isn’t an inventory SpoolPrintScan can read. Choose the inventory file that ends in .json.")
            return nil
        }
    }

    // MARK: Models

    /// A file with several models or plates, waiting for the person to choose one.
    struct Archive {
        struct Entry: Hashable { var title: String, name: String, plate: Int? }
        var data: Data
        var entries: [Entry]
    }
    var archive: Archive?

    private enum Opened { case model(ModelEdit), choice(Archive) }

    /// Opens an STL, 3MF or ZIP, from the file picker or shared from another app.
    func openModel(at url: URL) {
        guard !openingModel else { return }
        openingModel = true
        tab = .edit
        Task {
            defer { openingModel = false }
            do {
                show(try await Task.detached(priority: .userInitiated) { () throws -> Opened in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url)
                    // iOS leaves a copy here for every file shared with the app.
                    if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? FileManager.default.removeItem(at: url) }
                    guard url.pathExtension.lowercased() == "zip" else { return try Self.opened(data, name: url.lastPathComponent) }
                    let names = try ModelArchive.names(in: data)
                    guard let first = names.first else { throw ModelFileError.empty }
                    if names.count == 1 { return try Self.opened(ModelArchive.file(named: first, in: data), name: first) }
                    return .choice(Archive(data: data, entries: names.map { .init(title: ($0 as NSString).lastPathComponent, name: $0, plate: nil) }))
                }.value)
            } catch { reportModel(error) }
        }
    }

    func openModel(_ entry: Archive.Entry, in archive: Archive) {
        self.archive = nil
        guard !openingModel else { return }
        openingModel = true
        Task {
            defer { openingModel = false }
            do {
                show(try await Task.detached(priority: .userInitiated) {
                    if entry.plate != nil { return try Self.opened(archive.data, name: entry.name, plate: entry.plate) }
                    return try Self.opened(ModelArchive.file(named: entry.name, in: archive.data), name: entry.name)
                }.value)
            } catch { reportModel(error) }
        }
    }

    private func show(_ opened: Opened) {
        switch opened {
        case .model(let edit): open(edit)
        case .choice(let choice): archive = choice
        }
    }

    private func reportModel(_ error: Error) {
        switch error as? ModelFileError {
        case .tooLarge: report("That model is too large to edit on an iPhone.")
        case .empty: report("There is no 3D shape in that file.")
        default: report("That file couldn’t be opened. Choose an STL, a 3MF or a ZIP with one of them.")
        }
    }

    /// A 3MF with several plates asks which one first, because together they are far larger than a printer.
    nonisolated private static func opened(_ data: Data, name: String, plate: Int? = nil) throws -> Opened {
        let isThreeMF = name.lowercased().hasSuffix("3mf")
        if isThreeMF, plate == nil {
            let plates = try ThreeMF.plates(in: data)
            if !plates.isEmpty { return .choice(Archive(data: data, entries: plates.map { .init(title: $0.name, name: name, plate: $0.number) })) }
        }
        let found = isThreeMF ? try ThreeMF.load(data, plate: plate) : (mesh: try STL.read(data), colors: nil)
        let title = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        return .model(ModelEdit(name: plate.map { "\(title) plate \($0)" } ?? title, mesh: found.mesh, colors: found.colors))
    }

    /// Scans start slightly smoothed, because the camera leaves small bumps.
    func openScan(_ mesh: Mesh, name: String, doubt: [Float] = [], smooth: Int = 1, scan: ScanLibrary.Scan? = nil) {
        guard !openingModel else { return }
        openingModel = true
        Task {
            let edit = await Task.detached(priority: .userInitiated) { var edit = ModelEdit(name: name, mesh: mesh, doubt: doubt); if smooth > 0 { edit.smooth(smooth) }; return edit }.value
            openingModel = false
            open(edit, scan: scan)
        }
    }

    func openScan(_ scan: ScanLibrary.Scan, improved: Bool = false, sharp: Bool = false) {
        guard !openingModel else { return }
        openingModel = true
        Task {
            let found = try? await Task.detached(priority: .userInitiated) { () -> (Mesh, [Float]) in
                guard improved || sharp else { return (try Mesh.scan(at: scan.firstModel), []) }
                let blend = try PropertyListDecoder().decode(BlendedScan.self, from: Data(contentsOf: sharp ? scan.sharpModel : scan.improvedModel))
                return (blend.mesh, blend.doubt)
            }.value
            openingModel = false
            if let found { openScan(found.0, name: scan.name, doubt: found.1, smooth: sharp ? 0 : 1, scan: improved || sharp ? nil : scan) } else { report("That scan couldn’t be opened.") }
        }
    }

    /// Opens a model from a search.
    func edit(_ edit: ModelEdit) {
        open(edit)
    }

    /// Closes the editor first, with the pages on top of it. They would keep the model they were opened with.
    private func open(_ edit: ModelEdit, scan: ScanLibrary.Scan? = nil) {
        tab = .edit
        guard model != nil else { modelScan = scan; model = edit; return }
        model = nil
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            modelScan = scan
            model = edit
        }
    }

    // MARK: Mailboxes

    /// Signs in once to check the details, then keeps the password in the iPhone's keychain.
    func connect(_ provider: MailProvider, address: String, password: String) async throws {
        let account = MailAccount(provider: provider, address: address.trimmingCharacters(in: .whitespacesAndNewlines))
        let connection = TLSConnection(host: provider.host)
        let session = IMAPSession(connection: connection)
        do { try await session.signIn(user: account.address, password: password) }
        catch { await connection.close(); throw error }
        await session.signOut()
        try Keychain.set(password, for: account.id)
        accounts.removeAll { $0.id == account.id }
        accounts.append(account)
        save()
    }

    func disconnect(_ account: MailAccount) {
        Keychain.remove(account.id)
        accounts.removeAll { $0.id == account.id }
        save()
    }

    func startScan() {
        guard scan == nil, !accounts.isEmpty else { return }
        scan = Task {
            await runScan()
            scanStatus = nil
            scan = nil
        }
    }

    func stopScan() { scan?.cancel() }

    private func runScan() async {
        var next = ledger
        var added: [Purchase] = []
        var scanned: [MailAccount] = []
        var failures: [String] = []
        var findings: [EmailFindings] = []
        let started = Date()
        for account in accounts {
            scanStatus = "Searching \(account.provider.name)"
            guard let password = Keychain.get(account.id) else {
                failures.append("\(account.provider.name) needs its password again. Remove it and add it again.")
                continue
            }
            // The first scan covers three years. Later ones go back a month, for deliveries of orders already found.
            let since = (account.lastScan ?? started.addingTimeInterval(-35 * 30 * 86_400)).addingTimeInterval(-30 * 86_400)
            do {
                findings += try await MailScan.run(provider: account.provider, user: account.address, password: password, since: since, connection: TLSConnection(host: account.provider.host)) { read, total in
                    await self.show("Reading \(account.provider.name) email \(read + 1) of \(total)")
                }
                var done = account
                done.lastScan = started
                scanned.append(done)
            } catch {
                if Task.isCancelled { return }
                failures.append("\(account.provider.name): \(error.mailMessage(for: account.provider))")
            }
        }
        for finding in findings { added += next.apply(finding) }
        // An order that was cancelled in a later email never reached the shelf.
        added = added.compactMap { new in next.purchases.first { $0.id == new.id && $0.status != .cancelled } }
        review = ScanReview(ledger: next, added: added, scanned: scanned, failures: failures)
    }

    private func show(_ status: String) { scanStatus = status }

    func accept(_ review: ScanReview, without rejected: Set<String>) {
        var next = review.ledger
        for purchase in review.added where rejected.contains(purchase.id) { next.reject(purchase) }
        ledger = next
        for account in review.scanned {
            if let at = accounts.firstIndex(where: { $0.id == account.id }) { accounts[at].lastScan = account.lastScan }
        }
        save()
        self.review = nil
    }
}

extension MailProvider {
    var name: String { self == .gmail ? "Gmail" : "iCloud Mail" }
}

extension Error {
    func mailMessage(for provider: MailProvider) -> String {
        switch self as? MailError {
        case .signInRefused: "The address or app password wasn’t accepted. Your normal \(provider == .gmail ? "Google" : "Apple") password won’t work here."
        case .server(let text): "\(provider.name) answered with an error: \(text)"
        case .closed, nil: "Couldn’t reach \(provider.name). Check your connection and try again."
        }
    }
}
