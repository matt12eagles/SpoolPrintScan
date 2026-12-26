import CPrinterLink
import Foundation

/// A printer on the home network. Its access code is kept separately, in the keychain.
public struct PrinterAddress: Codable, Equatable, Sendable {
    public var host: String
    /// Recognizes the printer again, so its access code never goes to another machine.
    public var fingerprint: Data
    public var serial: String
    /// The same for the printer's status service, when that has a certificate of its own.
    public var statusFingerprint: Data?

    public init(host: String, fingerprint: Data, serial: String) {
        self.host = host
        self.fingerprint = fingerprint
        self.serial = serial
    }
}

/// A Bambu printer that answered on the home network.
public struct FoundPrinter: Equatable, Sendable, Identifiable {
    public var host: String
    public var fingerprint: Data
    public var serial: String
    public var id: String { serial + host }

    public init(host: String, fingerprint: Data, serial: String) {
        self.host = host
        self.fingerprint = fingerprint
        self.serial = serial
    }

    /// Nil for a model that is newer than this app.
    public var model: String? { Printer.model(serial: serial) }
}

public enum PrinterLinkError: Int32, Error, Equatable, Sendable {
    case unreachable = 1, notAPrinter, changed, badCode, noCard, full, lost
    case badFile = 9
}

/// Puts sliced files on the microSD card or USB stick in a Bambu printer over Wi-Fi. It can't start a print.
public enum PrinterLink {
    /// Signs in once and returns the address to remember.
    public static func check(host: String, code: String, port: Int = 990) async throws -> PrinterAddress {
        try await run { watcher in
            var about = pl_about()
            let result = withPrinter(host, port, code, nil) { pl_check($0, &about, step, watcher) }
            try finish(result)
            return details(about, host)
        }
    }

    /// Sends a sliced file and returns the name it got on the card. Never replaces a file that is already there.
    public static func send(_ file: URL, named name: String, to printer: PrinterAddress, code: String, port: Int = 990,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> String {
        try await run(progress) { watcher in
            var stored = [CChar](repeating: 0, count: 256)
            let size = stored.count
            let result = withPrinter(printer.host, port, code, printer.fingerprint, plainFile: Printer.mayNeedPlainFiles(serial: printer.serial)) {
                pl_send($0, file.path, fileName(for: name), ".gcode.3mf", &stored, size, step, watcher)
            }
            try finish(result)
            return String(cString: stored)
        }
    }

    /// A name the printer's screen can show and its file server accepts.
    public static func fileName(for name: String) -> String {
        let plain = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
        let kept = plain.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", "-", "_", "(", ")": Character(scalar)
            default: " "
            }
        }
        let words = String(kept).split(separator: " ").joined(separator: " ")
        let short = String(words.prefix(60)).trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? "Model" : short
    }

    // MARK: What is loaded

    /// Asks the printer which rolls are in its AMS and on its spool holder. Reads only: nothing on the printer changes.
    /// Bambu's guide for older printers is to not ask more than once every five minutes, because it slows them down.
    /// Also returns the address to remember, which can have learned the status service's certificate.
    public static func loaded(in printer: PrinterAddress, code: String, port: Int = 8883) async throws -> (rolls: LoadedRolls, printer: PrinterAddress) {
        try await run { watcher in
            var printer = printer
            func ask(_ pin: Data) -> (Int32, LoadedRolls?) {
                let answer = Answer()
                let result = withPrinter(printer.host, port, code, pin) { to in
                    pl_status(to, printer.serial, { report, size, context in
                        guard let report else { return 0 }
                        let answer = Unmanaged<Answer>.fromOpaque(context!).takeUnretainedValue()
                        answer.rolls = LoadedRolls(report: Data(bytes: report, count: size))
                        return answer.rolls == nil ? 0 : 1
                    }, Unmanaged.passUnretained(answer).toOpaque(), step, watcher)
                }
                return (result, answer.rolls)
            }
            var (result, rolls) = ask(printer.statusFingerprint ?? printer.fingerprint)
            if result == Int32(PL_CHANGED), printer.statusFingerprint == nil {
                // A different certificate than the file server's. Accepted once, as at the setup, if it names the same printer.
                var about = pl_about()
                try finish(withPrinter(printer.host, port, "", nil) { pl_meet($0, &about, step, watcher) })
                let met = details(about, printer.host)
                guard about.bambu != 0, met.serial == printer.serial else { throw PrinterLinkError.changed }
                (result, rolls) = ask(met.fingerprint)
                if result == Int32(PL_OK) { printer.statusFingerprint = met.fingerprint }
            }
            try finish(result)
            guard let rolls else { throw PrinterLinkError.lost }
            return (rolls, printer)
        }
    }

    private final class Answer { var rolls: LoadedRolls? }

    // MARK: Finding printers

    /// Looks once for Bambu printers at the addresses of the networks this device is on, and tells of each as soon as it answers.
    /// The access code isn't needed or sent. A large network takes up to 16 seconds.
    /// Bambu's own programs listen for the printer's announcements instead, which Apple allows only with a special permission.
    /// Throws `unreachable` without a home network, or while the iPhone doesn't let the app use it.
    @discardableResult
    public static func find(each: @escaping @Sendable (FoundPrinter) -> Void = { _ in }) async throws -> [FoundPrinter] {
        try await find(at: HomeNetwork.current().flatMap(\.others), each: each)
    }

    static func find(at hosts: [UInt32], port: Int = 990, wait: Int = 1000, each: @escaping @Sendable (FoundPrinter) -> Void = { _ in }) async throws -> [FoundPrinter] {
        try await run { watcher in
            var found: [FoundPrinter] = [], reached = false
            for start in stride(from: 0, to: hosts.count, by: 64) {
                let some = Array(hosts[start..<min(start + 64, hosts.count)])
                var open = [UInt8](repeating: 0, count: some.count)
                let result = pl_open(some, some.count, Int32(port), Int32(wait), &open, step, watcher)
                if result == Int32(PL_UNREACHABLE) { continue }
                try finish(result)
                reached = true
                for (address, answered) in zip(some, open) where answered == 1 {
                    let host = HomeNetwork.text(address)
                    var about = pl_about()
                    let result = withPrinter(host, port, "", nil) { pl_meet($0, &about, step, watcher) }
                    if result == Int32(PL_CANCELLED) { throw CancellationError() }
                    guard result == Int32(PL_OK), about.bambu != 0 else { continue }
                    let known = details(about, host), printer = FoundPrinter(host: host, fingerprint: known.fingerprint, serial: known.serial)
                    found.append(printer)
                    each(printer)
                }
            }
            guard reached else { throw PrinterLinkError.unreachable }
            return found
        }
    }

    // MARK: The C side

    private static func details(_ about: pl_about, _ host: String) -> PrinterAddress {
        let serial = withUnsafeBytes(of: about.serial) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return PrinterAddress(host: host, fingerprint: withUnsafeBytes(of: about.pin) { Data($0) }, serial: serial)
    }

    private final class Watcher: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var last = -1
        let progress: @Sendable (Double) -> Void
        init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
        var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        func stop() { lock.lock(); stopped = true; lock.unlock() }
        func tell(_ sent: Int64, of total: Int64) {
            guard total > 0 else { return }
            let percent = Int(sent * 100 / total)
            if percent != last { last = percent; progress(Double(percent) / 100) }
        }
    }

    private static let step: pl_progress = { sent, total, context in
        let watcher = Unmanaged<Watcher>.fromOpaque(context!).takeUnretainedValue()
        watcher.tell(sent, of: total)
        return watcher.isStopped ? 1 : 0
    }

    private static let queue = DispatchQueue(label: "printer", qos: .userInitiated)

    private static func run<T: Sendable>(_ progress: @escaping @Sendable (Double) -> Void = { _ in }, _ work: @escaping @Sendable (UnsafeMutableRawPointer) throws -> T) async throws -> T {
        let watcher = Watcher(progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                queue.async {
                    done.resume(with: Result { try withExtendedLifetime(watcher) { try work(Unmanaged.passUnretained(watcher).toOpaque()) } })
                }
            }
        } onCancel: { watcher.stop() }
    }

    private static func withPrinter(_ host: String, _ port: Int, _ code: String, _ pin: Data?, plainFile: Bool = false, _ body: (UnsafePointer<pl_printer>) -> Int32) -> Int32 {
        host.withCString { host in
            code.withCString { code in
                (pin ?? Data(count: 32)).withUnsafeBytes { bytes in
                    var printer = pl_printer(host: host, port: Int32(port), code: code, pin: pin == nil ? nil : bytes.bindMemory(to: UInt8.self).baseAddress, plain_ok: plainFile ? 1 : 0)
                    return withUnsafePointer(to: &printer, body)
                }
            }
        }
    }

    private static func finish(_ result: Int32) throws {
        if result == Int32(PL_OK) { return }
        if result == Int32(PL_CANCELLED) { throw CancellationError() }
        throw PrinterLinkError(rawValue: result) ?? .lost
    }
}
