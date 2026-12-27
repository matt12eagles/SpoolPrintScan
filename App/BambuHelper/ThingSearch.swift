import AuthenticationServices
import FilamentCore
import SwiftUI
import UIKit

extension Thingiverse {
    static let keychainName = "thingiverse"

    /// Set once the person has added their key.
    static var saved: Thingiverse? {
        guard Features.thingiverseSearch else { return nil }
        #if DEBUG
        if let sample { return sample }
        #endif
        return Keychain.get(keychainName).map(live)
    }

    static func live(key: String) -> Thingiverse {
        Thingiverse(key: key) { request in
            let (data, response) = try await session.data(for: request, delegate: KeepKeyHome())
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    /// Thingiverse's agreement bars storing results, so nothing is cached on disk.
    private static let session = URLSession(configuration: .ephemeral)
}

/// Downloads are passed on to a file server, which must not get the key.
private final class KeepKeyHome: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        var request = request
        if request.url?.host != response.url?.host { request.setValue(nil, forHTTPHeaderField: "Authorization") }
        return request
    }
}

extension ThingiverseSignIn {
    /// The page passes Thingiverse's answer on to this address, which only the app that opened the sign-in gets.
    private static let scheme = "spoolprintscan"

    /// Opens Thingiverse's own sign-in page and keeps the token. False when the person closes it.
    @MainActor static func start(with browser: WebAuthenticationSession) async throws -> Bool {
        let signIn = ThingiverseSignIn(client: "d7534ac1035c28bd72dd", callback: "https://matt12eagles.github.io/SpoolPrintScan/signed-in.html")
        let answer: URL
        do { answer = try await browser.authenticate(using: signIn.page, callbackURLScheme: scheme) }
        catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin { return false }
        let token = try signIn.token(in: answer)
        let (facts, _) = try await URLSession(configuration: .ephemeral).data(for: signIn.question(about: token))
        guard signIn.isOurs(facts) else { throw Problem.unreadable }
        try Keychain.set(token, for: Thingiverse.keychainName)
        return true
    }
}

struct FoundThing: Identifiable {
    var thing: Thing
    var photo: UIImage?
    var look: PhotoLook
    /// Nil until the app has asked Thingiverse for the model's list of files.
    var hasThreeMF: Bool?
    var id: Int { thing.id }
}

@MainActor @Observable
final class ThingSearch {
    private(set) var found: [FoundThing] = []
    private(set) var status: String?
    private(set) var message: String?
    private(set) var hasMore = false
    private(set) var needsKey = false
    private(set) var words = ""
    /// The Thingiverse list shown, or nil after a search.
    private(set) var list: Thingiverse.List?
    /// Shows only models that come with a 3MF.
    var onlyThreeMF = false { didSet { if onlyThreeMF, !oldValue, !needsKey, !found.isEmpty, status == nil { load(checking: true) } } }
    var shown: [FoundThing] { onlyThreeMF ? found.filter { $0.hasThreeMF == true } : found }
    private var page = 1
    /// How many matches are enough before the app stops looking further by itself, and how many pages it looks at in one go.
    private static let enough = 6, pagesAtOnce = 3
    private var task: Task<Void, Never>?

    func start(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        self.words = words
        list = nil
        page = 1
        found = []
        load()
    }

    func browse(_ list: Thingiverse.List) {
        words = ""
        self.list = list
        page = 1
        found = []
        load()
    }

    func more() { page += 1; load() }

    func clear() {
        task?.cancel()
        found = []
        list = nil
        status = nil
        message = nil
        hasMore = false
    }

    /// `checking` starts with the files of the models that are already here.
    private func load(checking: Bool = false) {
        task?.cancel()
        message = nil
        hasMore = false
        guard let site = Thingiverse.saved else { needsKey = true; status = nil; return }
        needsKey = false
        status = list == nil ? "Searching Thingiverse" : "Getting models from Thingiverse"
        let words = words, list = list
        task = Task {
            do {
                var pages = 0, before = shown.count
                if checking { before = 0; hasMore = found.count >= Thingiverse.pageSize / 2; try await checkFiles(site) }
                while pages == 0 && !checking || onlyThreeMF && shown.count - before < Self.enough && pages < Self.pagesAtOnce && hasMore {
                    if pages > 0 || checking { page += 1 }
                    pages += 1
                    let page = page
                    let things = if let list { try await site.browse(list, page: page) } else { try await site.search(words, page: page) }
                    var ready: [FoundThing] = []
                    try await withThrowingTaskGroup(of: FoundThing.self) { group in
                        for thing in things { group.addTask { await Self.look(at: thing, site) } }
                        for try await one in group {
                            ready.append(one)
                            if !Task.isCancelled { status = "Reading colors from photo \(ready.count) of \(things.count)" }
                        }
                    }
                    guard !Task.isCancelled else { return }
                    let order = Dictionary(things.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let known = Set(found.map(\.id))
                    found += ready.filter { !known.contains($0.id) }.sorted { order[$0.id]! < order[$1.id]! }
                    hasMore = things.count >= Thingiverse.pageSize / 2
                    if onlyThreeMF { try await checkFiles(site) }
                    guard !Task.isCancelled else { return }
                }
                if found.isEmpty { message = list == nil ? "Nothing found for “\(words)”. Try a simpler word." : "Thingiverse has no models in this list right now." }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? ThingiverseError == .badKey { needsKey = true }
                message = Self.words(for: error)
            }
            status = nil
        }
    }

    /// Asks for the files of every model that wasn't checked yet, a few at a time, because Thingiverse limits how often an app may ask.
    private func checkFiles(_ site: Thingiverse) async throws {
        let open = found.filter { $0.hasThreeMF == nil }.map(\.thing)
        var done = 0
        for start in stride(from: 0, to: open.count, by: 6) {
            try await withThrowingTaskGroup(of: (Int, Bool).self) { group in
                for thing in open[start..<min(start + 6, open.count)] { group.addTask { (thing.id, try await site.hasThreeMF(thing)) } }
                for try await (id, has) in group {
                    done += 1
                    guard !Task.isCancelled else { return }
                    if let at = found.firstIndex(where: { $0.id == id }) { found[at].hasThreeMF = has }
                    status = "Looking for 3MF files, model \(done) of \(open.count)"
                }
            }
            try Task.checkCancellation()
        }
    }

    nonisolated private static func look(at thing: Thing, _ site: Thingiverse) async -> FoundThing {
        guard let url = thing.photo, let data = try? await site.photo(at: url), let image = small(data, 600) else { return FoundThing(thing: thing, look: PhotoLook(colors: [])) }
        return FoundThing(thing: thing, photo: UIImage(cgImage: image), look: look(in: image))
    }

    nonisolated private static func small(_ data: Data, _ side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }

    nonisolated private static func look(in image: CGImage) -> PhotoLook {
        let scale = 64 / Double(max(image.width, image.height))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? PhotoColors.look(in: bytes, width: width, height: height) : PhotoLook(colors: [])
    }

    static func words(for error: Error) -> String {
        if let problem = error as? ThingiverseSignIn.Problem {
            return problem == .refused ? "Thingiverse didn’t let the app in. Try again and choose Allow." : "The sign-in didn’t finish. Try again."
        }
        return switch error as? ThingiverseError {
        case .badKey: "Thingiverse wants you to sign in again."
        case .busy: "Thingiverse is limiting searches right now. Wait five minutes and try again."
        case .notFound: "That model is no longer on Thingiverse."
        case .unavailable(let status): "Thingiverse isn’t answering right now (error \(status)). Try again later."
        case .unreadable: "Thingiverse’s answer couldn’t be read. The app may need an update."
        case nil: "Thingiverse couldn’t be reached. Check your connection and try again."
        }
    }
}
