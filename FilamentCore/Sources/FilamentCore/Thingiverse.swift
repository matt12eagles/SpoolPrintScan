import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One model in Thingiverse's search results.
public struct Thing: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var maker: String
    public var page: URL
    public var photo: URL?

    public init(id: Int, name: String, maker: String, page: URL, photo: URL?) {
        self.id = id
        self.name = name
        self.maker = maker
        self.page = page
        self.photo = photo
    }
}

/// What Thingiverse only tells about a single model.
public struct ThingDetails: Hashable, Sendable {
    public var license: String
    /// False unless Thingiverse says the license allows changes.
    public var mayChange: Bool
    public var files: [ThingFile]
}

public struct ThingFile: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var bytes: Int
    public var download: URL
}

public enum ThingiverseError: Error, Equatable { case badKey, busy, notFound, unavailable(Int), unreadable }

/// Thingiverse's official API. Nothing it returns is saved.
public struct Thingiverse: Sendable {
    static let host = "api.thingiverse.com"
    public static let pageSize = 30
    private let key: String
    private let fetch: @Sendable (URLRequest) async throws -> (Data, Int)

    /// `fetch` returns the body and the HTTP status.
    public init(key: String, fetch: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fetch = fetch
    }

    public func search(_ words: String, page: Int = 1) async throws -> [Thing] {
        let request = try request("/search/\(Self.escaped(words))/", ["type": "things", "sort": "relevant", "page": "\(page)", "per_page": "\(Self.pageSize)"])
        do { return try Self.things(in: try await load(request)) }
        catch ThingiverseError.notFound { return [] }
    }

    /// Thingiverse's own lists, to look through without searching.
    public enum List: String, CaseIterable, Sendable { case popular, featured, newest }

    public func browse(_ list: List, page: Int = 1) async throws -> [Thing] {
        do { return try Self.things(in: try await load(request("/\(list.rawValue)", ["page": "\(page)", "per_page": "\(Self.pageSize)"]))) }
        catch let error as ThingiverseError where error != .badKey && error != .busy {
            // The lists are less documented than the search, which can sort a very broad word much the same way.
            let request = try request("/search/print/", ["type": "things", "sort": list == .newest ? "newest" : "popular", "page": "\(page)", "per_page": "\(Self.pageSize)"])
            return try Self.things(in: try await load(request))
        }
    }

    public func details(of thing: Thing) async throws -> ThingDetails {
        async let about = load(request("/things/\(thing.id)"))
        async let files = load(request("/things/\(thing.id)/files"))
        return try await Self.details(about: about, files: files)
    }

    /// The maker's pictures of a model, large enough to read colors from.
    public func pictures(of thing: Thing) async throws -> [URL] { try Self.pictures(in: await load(request("/things/\(thing.id)/images"))) }

    /// Whether a model comes with a 3MF, the only file here that can hold colors.
    public func hasThreeMF(_ thing: Thing) async throws -> Bool {
        do {
            let answer = try await load(request("/things/\(thing.id)/files"))
            guard let files = try? JSONDecoder().decode([Lenient<File>].self, from: answer) else { throw ThingiverseError.unreadable }
            return files.contains { $0.value.map { ($0.name as NSString).pathExtension.lowercased() == "3mf" } ?? false }
        } catch ThingiverseError.notFound { return false }
    }

    public func download(_ file: ThingFile) async throws -> Data { try await load(request(for: file.download)) }

    /// Photos come from a public address, so the key isn't sent with them.
    public func photo(at url: URL) async throws -> Data { try await load(URLRequest(url: url)) }

    private func load(_ request: URLRequest) async throws -> Data {
        let (data, status) = try await fetch(request)
        switch status {
        case 200..<300: return data
        // A web page instead of an answer comes from the site's guard, and says nothing about the key.
        case 403 where data.first { !" \r\n\t".utf8.contains($0) } == UInt8(ascii: "<"): throw ThingiverseError.unavailable(status)
        case 401, 403: throw ThingiverseError.badKey
        case 404: throw ThingiverseError.notFound
        case 429: throw ThingiverseError.busy
        default: throw ThingiverseError.unavailable(status)
        }
    }

    func request(_ path: String, _ query: [String: String] = [:]) throws -> URLRequest {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = Self.host
        parts.percentEncodedPath = path
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { throw ThingiverseError.unreadable }
        return request(for: url)
    }

    /// The key only ever goes to Thingiverse's own API.
    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if url.scheme == "https", url.host == Self.host { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }

    static func escaped(_ words: String) -> String {
        words.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")) ?? ""
    }

    // MARK: Reading the answers

    /// Skips an entry it can't read instead of failing the whole list.
    private struct Lenient<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    /// A search wraps its models in `hits`, a list is just the models.
    private struct Found: Decodable {
        struct Hit: Decodable {
            struct Creator: Decodable { var name: String? }
            var id: Int
            var name: String
            var creator: Creator?
            var public_url: String?
            var preview_image: String?
            var thumbnail: String?
            var is_nsfw: Bool?
        }
        var hits: [Lenient<Hit>]
        enum CodingKeys: CodingKey { case hits }
        init(from decoder: Decoder) throws {
            if let list = try? [Lenient<Hit>](from: decoder) { hits = list }
            else { hits = try decoder.container(keyedBy: CodingKeys.self).decode([Lenient<Hit>].self, forKey: .hits) }
        }
    }

    static func things(in data: Data) throws -> [Thing] {
        guard let found = try? JSONDecoder().decode(Found.self, from: data) else { throw ThingiverseError.unreadable }
        return found.hits.compactMap(\.value).filter { $0.is_nsfw != true }.map { hit in
            let photo = [hit.preview_image, hit.thumbnail].compactMap { $0.flatMap(secure) }.first
            return Thing(id: hit.id, name: hit.name, maker: hit.creator?.name ?? "Unknown maker",
                         page: hit.public_url.flatMap(secure) ?? URL(string: "https://www.thingiverse.com/thing:\(hit.id)")!, photo: photo)
        }
    }

    private struct Picture: Decodable {
        struct Size: Decodable { var type: String?, size: String?, url: String? }
        var sizes: [Lenient<Size>]?
    }

    static func pictures(in data: Data) throws -> [URL] {
        guard let list = try? JSONDecoder().decode([Lenient<Picture>].self, from: data) else { throw ThingiverseError.unreadable }
        return list.compactMap(\.value).compactMap { picture in
            let sizes = (picture.sizes ?? []).compactMap(\.value)
            // Displays keep the whole picture. Previews and thumbnails can be cropped.
            for (type, size) in [("display", "large"), ("display", "medium"), ("preview", "featured"), ("preview", "large"), ("display", "small")] {
                if let url = sizes.first(where: { $0.type == type && $0.size == size })?.url.flatMap(secure) { return url }
            }
            return sizes.lazy.compactMap { $0.url.flatMap(secure) }.first
        }
    }

    private struct About: Decodable { var license: String?; var allows_derivatives: Bool? }
    private struct File: Decodable { var id: Int; var name: String; var size: Int?; var download_url: String? }

    static func details(about: Data, files: Data) throws -> ThingDetails {
        guard let about = try? JSONDecoder().decode(About.self, from: about), let files = try? JSONDecoder().decode([Lenient<File>].self, from: files) else { throw ThingiverseError.unreadable }
        let license = about.license ?? ""
        let barred = license.lowercased().contains("no derivative") || license.lowercased().contains("all rights reserved") || license.isEmpty
        return ThingDetails(license: license, mayChange: about.allows_derivatives == true && !barred, files: files.compactMap(\.value).compactMap { file in
            guard ["stl", "3mf"].contains((file.name as NSString).pathExtension.lowercased()), let url = file.download_url.flatMap(secure) else { return nil }
            return ThingFile(id: file.id, name: file.name, bytes: file.size ?? 0, download: url)
        })
    }

    private static func secure(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), parts.scheme == "https" || parts.scheme == "http", parts.host != nil else { return nil }
        parts.scheme = "https"
        return parts.url
    }
}
