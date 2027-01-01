import BambuEngine
import FilamentCore
import Foundation
import Observation

/// The printer on the home network. The access code is in the keychain, the rest in the settings.
enum SavedPrinter {
    private static let setting = "printerAddress", keychainName = "printer"

    static var address: PrinterAddress? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["START_SCREEN"] == "sent" { return PrinterAddress(host: "192.168.1.20", fingerprint: Data(), serial: "01P00A000000001") }
        #endif
        guard Keychain.get(keychainName) != nil else { return nil }
        return UserDefaults.standard.data(forKey: setting).flatMap { try? JSONDecoder().decode(PrinterAddress.self, from: $0) }
    }

    static var code: String? { Keychain.get(keychainName) }

    static func save(_ address: PrinterAddress, code: String) throws {
        try Keychain.set(code, for: keychainName)
        UserDefaults.standard.set(try JSONEncoder().encode(address), forKey: setting)
    }

    static func remove() {
        Keychain.remove(keychainName)
        UserDefaults.standard.removeObject(forKey: setting)
    }
}

/// Looks for printers on the Wi-Fi until one answers or 45 seconds have passed.
@MainActor @Observable
final class PrinterSearch {
    private(set) var found: [FoundPrinter] = []
    private(set) var isLooking = false
    /// The network couldn't be used at all: no Wi-Fi, or the app isn't allowed to.
    private(set) var isBlocked = false
    private var work: Task<Void, Never>?

    func start() {
        guard !isLooking else { return }
        isLooking = true
        isBlocked = false
        found = []
        work = Task {
            // The first tries fail while the iPhone asks to allow the local network.
            let end = ContinuousClock.now + .seconds(45)
            while found.isEmpty, !Task.isCancelled, ContinuousClock.now < end {
                do {
                    try await PrinterLink.find { printer in Task { @MainActor in self.add(printer) } }
                    isBlocked = false
                } catch is CancellationError { return }
                catch { isBlocked = true }
                if found.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            }
            if !Task.isCancelled { isLooking = false }
        }
    }

    private func add(_ printer: FoundPrinter) {
        if isLooking, !found.contains(printer) { found.append(printer) }
    }

    func stop() {
        work?.cancel()
        isLooking = false
    }
}

/// Slices a model on this iPhone and puts the file on the printer. The print itself is started in Bambu Handy.
@MainActor @Observable
final class PrintSender {
    struct Sent: Equatable {
        var file: String
        var print: SlicedPrint
        var material = PrintMaterial.pla
        /// The app added supports by itself, because parts hang in mid-air.
        var addedSupports = false
    }

    enum Stage: Equatable {
        case idle
        case slicing(Int, PrintMaterial, supports: Bool)
        case sending(Double)
        case sent(Sent)
        case failed(String)
    }

    private(set) var stage = Stage.idle
    private var work: Task<Void, Never>?
    private var run = 0

    init(stage: Stage = .idle) { self.stage = stage }

    var isWorking: Bool {
        switch stage {
        case .slicing, .sending: true
        case .idle, .sent, .failed: false
        }
    }

    /// Without a choice for supports, they are added only when the slicer finds parts in mid-air.
    func start(_ name: String, _ parts: [ModelPart], printer: String, material: PrintMaterial, supports: Bool?) {
        work?.cancel()
        run += 1
        let id = run
        stage = .slicing(0, material, supports: supports ?? false)
        work = Task {
            do {
                let sent = try await send(name, parts, printer, material, supports, id)
                show(.sent(sent), id)
            } catch is CancellationError { show(.idle, id) }
            catch { show(.failed(Self.words(for: error)), id) }
        }
    }

    func stop() {
        work?.cancel()
        run += 1
        if isWorking { stage = .idle }
    }

    private func show(_ stage: Stage, _ id: Int) { if id == run { self.stage = stage } }

    private func send(_ name: String, _ parts: [ModelPart], _ printer: String, _ material: PrintMaterial, _ supports: Bool?, _ id: Int) async throws -> Sent {
        guard let address = SavedPrinter.address, let code = SavedPrinter.code else { throw ProjectMaker.Failure(message: "Set up your printer first.") }
        // A file sliced for another model could run its nozzle into something.
        if let real = Printer.model(serial: address.serial), real != printer { throw ProjectMaker.Failure(message: "The app is connected to a \(real), but “\(printer)” is chosen. Choose the \(real), or connect the other printer.") }
        let file = URL.temporaryDirectory.appending(path: "Send/\(UUID().uuidString).gcode.3mf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }
        var print = try await slice(name, parts, printer, material, supports ?? false, file, id), added = false
        if supports == nil, print.needsSupports {
            print = try await slice(name, parts, printer, material, true, file, id)
            added = true
        }
        show(.sending(0), id)
        let stored = try await deliver(file, name, address, code, id)
        return Sent(file: stored, print: print, material: material, addedSupports: added)
    }

    /// A router can give the printer another address. Then this looks for the same printer once and remembers where it is.
    private func deliver(_ file: URL, _ name: String, _ address: PrinterAddress, _ code: String, _ id: Int) async throws -> String {
        let progress: @Sendable (Double) -> Void = { part in
            Task { @MainActor in if case .sending = self.stage { self.show(.sending(part), id) } }
        }
        do { return try await PrinterLink.send(file, named: name, to: address, code: code, progress: progress) }
        catch let error as PrinterLinkError where [.unreachable, .notAPrinter, .changed].contains(error) {
            let found = try? await PrinterLink.find()
            try Task.checkCancellation()
            guard let same = found?.first(where: { $0.fingerprint == address.fingerprint }) else { throw error }
            let moved = PrinterAddress(host: same.host, fingerprint: address.fingerprint, serial: address.serial)
            try SavedPrinter.save(moved, code: code)
            return try await PrinterLink.send(file, named: name, to: moved, code: code, progress: progress)
        }
    }

    private func slice(_ name: String, _ parts: [ModelPart], _ printer: String, _ material: PrintMaterial, _ supports: Bool, _ file: URL, _ id: Int) async throws -> SlicedPrint {
        show(.slicing(0, material, supports: supports), id)
        return try await ProjectMaker.slice(name, parts, printer: printer, material: material, supports: supports, to: file) { percent in
            Task { @MainActor in
                if case .slicing(let shown, material, supports) = self.stage, percent > shown { self.show(.slicing(percent, material, supports: supports), id) }
            }
        }
    }

    private static var storage: String { SavedPrinter.address.flatMap { Printer.model(serial: $0.serial) }.flatMap(Printer.storage)?.rawValue ?? "microSD card or USB stick" }

    static func words(for error: Error) -> String {
        switch error as? PrinterLinkError {
        case .unreachable: "Your printer didn’t answer. Check that it’s on, that this iPhone is on the same Wi-Fi, and that SpoolPrintScan may use the local network in the iPhone’s settings."
        case .notAPrinter: "Something answered at that address, but not a Bambu printer. Change the printer’s details and let the app find it."
        case .changed: "A different machine answered than the one you set up, so the app didn’t send your access code. If it’s a new printer, set it up again."
        case .badCode: "The printer didn’t accept the access code. Compare it with the one on the printer’s screen."
        case .noCard: "The printer didn’t take the file. Check that a \(storage) is in it."
        case .full: "There isn’t enough room on the printer’s \(storage)."
        case .lost: "The connection broke before the whole file arrived. Move closer to the Wi-Fi and try again."
        case .badFile: "The printer can’t use that file name. Rename the model and try again."
        case nil: error.localizedDescription
        }
    }
}
