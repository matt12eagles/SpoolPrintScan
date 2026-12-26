import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import FilamentCore

final class SearchTests: XCTestCase {
    private let red = Filament(brand: "Bambu Lab", material: "PLA", color: "Red", hexes: ["#C12E1F"])
    private let white = Filament(brand: "Bambu Lab", material: "PLA", color: "Jade White", hexes: ["#FFFFFF"])
    private let blue = Filament(brand: "Bambu Lab", material: "PLA", color: "Blue", hexes: ["#0A2989"])
    private let black = Filament(brand: "Bambu Lab", material: "PLA", color: "Black", hexes: ["#000000"])

    /// A shaded ball on a background that gets darker toward the bottom. `other` colors its right part.
    private func photo(ball: (Double, Double, Double), other: (Double, Double, Double)? = nil, behind: (Double, Double, Double), radius: Double = 20) -> [UInt8] {
        var bytes: [UInt8] = []
        for y in 0..<64 {
            for x in 0..<64 {
                let dx = (Double(x) - 31.5) / radius, dy = (Double(y) - 31.5) / radius, r = dx * dx + dy * dy
                var color = behind, light = 1 - 0.12 * Double(y) / 63
                if r < 1 {
                    color = dx > 0.1 ? other ?? ball : ball
                    light = max(0.35, min(1, 0.45 + 0.65 * (-0.5 * dx - 0.6 * dy + 0.62 * (1 - r).squareRoot())))
                }
                let noise = Double((x * 7 + y * 13) % 5) - 2
                for part in [color.0, color.1, color.2] { bytes.append(UInt8(max(0, min(255, part * light + noise)))) }
                bytes.append(255)
            }
        }
        return bytes
    }

    private func match(_ bytes: [UInt8], _ filaments: [Filament]) -> PhotoMatch {
        PhotoMatch(colors: PhotoColors.main(in: bytes, width: 64, height: 64), filaments: filaments)
    }

    func testFindsTheObjectAndNotTheBackground() {
        for behind in [(240.0, 240.0, 240.0), (30, 90, 160), (170, 130, 90), (20, 20, 20)] {
            let found = match(photo(ball: (193, 46, 31), behind: behind), [red, white, blue, black])
            XCTAssertEqual(found.pairs.map(\.filament.color), ["Red"], "on \(behind)")
            XCTAssertEqual(found.fit, .anyColor, "on \(behind)")
            XCTAssertEqual(found.suggestion?.color, "Red", "on \(behind)")
        }
    }

    func testTwoColorsAndOneShort() {
        let bytes = photo(ball: (193, 46, 31), other: (10, 60, 190), behind: (235, 235, 235))
        XCTAssertEqual(Set(match(bytes, [red, white, blue]).pairs.map(\.filament.color)), ["Red", "Blue"])
        let short = match(bytes, [red, white])
        XCTAssertEqual(short.fit, .oneShort)
        XCTAssertEqual(short.pairs.filter { !$0.isClose }.count, 1)
        XCTAssertEqual(match(bytes, []).fit, .other)
    }

    /// A picture like the ones Thingiverse draws: a blue model on a gray floor with a lighter grid, and its reflection.
    private func drawn(_ model: (Double, Double, Double)) -> [UInt8] {
        var bytes: [UInt8] = []
        for y in 0..<48 {
            for x in 0..<64 {
                let floor = y > 18 ? 165.0 - Double(y) * 0.6 : 205, grid = y > 20 && (x % 9 == 0 || y % 8 == 0) ? 35.0 : 0
                let dx = Double(x - 32), dy = Double(y - 22)
                var color = (floor + grid, floor + grid, floor + grid)
                if dx * dx + dy * dy < 150 { let light = 0.75 + 0.5 * (1 - (dy + 12) / 24); color = (model.0 * light, model.1 * light, model.2 * light) }
                else if abs(dx) < 9, y > 33, y < 42 { color = (model.0 * 0.4 + 90, model.1 * 0.4 + 90, model.2 * 0.4 + 90) }
                bytes += [color.0, color.1, color.2].map { UInt8(min(255, max(0, $0))) } + [255]
            }
        }
        return bytes
    }

    func testDrawnPreviewsSayNothingAboutTheColor() {
        let look = PhotoColors.look(in: drawn((50, 100, 180)), width: 64, height: 48)
        XCTAssertTrue(look.isPreview)
        XCTAssertEqual(look.colors.count, 1)
        // The first roll is the one to use up, not the closest to that blue.
        let match = PhotoMatch(look: look, filaments: [red, blue])
        XCTAssertEqual(match.fit, .anyColor)
        XCTAssertEqual(match.suggestion, red)
        let yellow = PhotoColors.look(in: drawn((200, 190, 60)), width: 64, height: 48)
        XCTAssertFalse(yellow.isPreview)
        XCTAssertEqual(yellow.colors.count, 1)
        XCTAssertFalse(PhotoColors.look(in: photo(ball: (30, 90, 200), behind: (255, 255, 255)), width: 64, height: 64).isPreview)
    }

    func testWishesCountEachSearchOnce() throws {
        let short = match(photo(ball: (193, 46, 31), other: (0, 174, 66), behind: (235, 235, 235)), [red, white])
        let wanted = try XCTUnwrap(short.wanted())
        XCTAssertLessThan(ColorDistance.between(wanted.hexes[0], "#00AE42"), 16)
        XCTAssertNil(match(photo(ball: (193, 46, 31), behind: (235, 235, 235)), [white]).wanted())
        var history = SearchHistory()
        XCTAssertTrue(history.isEmpty)
        history.record("Dragon ", wanted: [wanted, wanted])
        history.record("dragon", wanted: [wanted, wanted, wanted])
        history.record("frog", wanted: [wanted])
        let wish = try XCTUnwrap(history.wishes(shelf: [red]).first)
        XCTAssertEqual(wish.filament.key, wanted.key)
        XCTAssertEqual(wish.models, 4)
        XCTAssertEqual(wish.searches, ["dragon", "frog"])
        XCTAssertTrue(history.wishes(shelf: [red, wanted]).isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(SearchHistory.self, from: JSONEncoder().encode(history)), history)
        for number in 0..<150 { history.record("search \(number)", wanted: []) }
        XCTAssertTrue(history.wishes(shelf: []).isEmpty)
    }

    func testManyColorPairs() {
        let rolls = [red, white, blue, black,
                     Filament(brand: "", material: "PLA", color: "Yellow", hexes: ["#F4EE2A"]), Filament(brand: "", material: "PLA", color: "Green", hexes: ["#00AE42"]),
                     Filament(brand: "", material: "PLA", color: "Orange", hexes: ["#FF6A13"]), Filament(brand: "", material: "PLA", color: "Gray", hexes: ["#8E9089"])]
        func rgb(_ hex: String) -> (Double, Double, Double) { let v = Int(hex.dropFirst(), radix: 16)!; return (Double(v >> 16), Double(v >> 8 & 255), Double(v & 255)) }
        var right = 0, total = 0, wrong: [String] = []
        for first in rolls { for second in rolls where first != second {
            // A dull blue-gray wall that matches none of them.
            let names = Set(match(photo(ball: rgb(first.hexes[0]), other: rgb(second.hexes[0]), behind: (120, 150, 175)), rolls).pairs.map(\.filament.color))
            total += 1
            if names == [first.color, second.color] { right += 1 } else { wrong.append("\(first.color)+\(second.color)=\(names.sorted())") }
        } }
        print("PAIRS \(right)/\(total) wrong: \(wrong.joined(separator: "; "))")
        XCTAssertGreaterThan(Double(right) / Double(total), 0.7)
    }

    func testObjectThatFillsTheFrame() {
        XCTAssertEqual(match(photo(ball: (193, 46, 31), behind: (193, 46, 31), radius: 80), [red, white, blue]).pairs.map(\.filament.color), ["Red"])
    }

    func testBadImages() {
        XCTAssertEqual(PhotoColors.main(in: [], width: 64, height: 64), [])
        XCTAssertEqual(PhotoColors.main(in: [1, 2, 3, 4], width: 1, height: 1), [])
    }

    private static let found = Data(#"""
    {"total": 4, "hits": [
      {"id": 1, "name": "Dragon", "public_url": "http://www.thingiverse.com/thing:1", "creator": {"id": 9, "name": "maker1"}, "preview_image": "https://cdn.thingiverse.com/a.jpg", "is_nsfw": false},
      {"id": 2, "name": "Hidden", "is_nsfw": true},
      {"id": "odd"},
      {"id": 3, "name": "Plain", "creator": null, "thumbnail": "https://cdn.thingiverse.com/b.jpg", "is_nsfw": null}]}
    """#.utf8)

    func testReadsSearchResults() throws {
        let things = try Thingiverse.things(in: Self.found)
        XCTAssertEqual(things.map(\.id), [1, 3])
        XCTAssertEqual(things[0].page.absoluteString, "https://www.thingiverse.com/thing:1")
        XCTAssertEqual(things[1].maker, "Unknown maker")
        XCTAssertEqual(things[1].photo?.lastPathComponent, "b.jpg")
        XCTAssertThrowsError(try Thingiverse.things(in: Data("<html>".utf8)))
    }

    func testBrowsesListsAndFallsBackToTheSearch() async throws {
        actor Seen { var paths: [String] = []; func add(_ request: URLRequest) { paths.append(request.url!.path + "?" + (request.url!.query ?? "")) } }
        let list = Data(#"[{"id": 7, "name": "Boat", "public_url": "http://www.thingiverse.com/thing:7", "thumbnail": "https://cdn.thingiverse.com/7.jpg"}, {"id": 8, "name": "Hidden", "is_nsfw": true}, {"name": "No id"}]"#.utf8)
        let seen = Seen()
        let site = Thingiverse(key: "k") { request in await seen.add(request); return (list, 200) }
        let things = try await site.browse(.popular, page: 2)
        XCTAssertEqual(things.map(\.id), [7])
        XCTAssertEqual(things[0].page.scheme, "https")
        let paths = await seen.paths
        XCTAssertEqual(paths, ["/popular?page=2&per_page=30"])

        let old = Thingiverse(key: "k") { request in request.url!.path.hasPrefix("/search") ? (Self.found, 200) : (Data(), 404) }
        let instead = try await old.browse(.newest)
        XCTAssertEqual(instead.map(\.id), [1, 3])
        let refused = Thingiverse(key: "k") { _ in (Data(), 401) }
        let guarded = Thingiverse(key: "k") { _ in (Data("<!DOCTYPE html>".utf8), 403) }
        do { _ = try await guarded.browse(.popular); XCTFail("A blocked request must be reported") } catch { XCTAssertEqual(error as? ThingiverseError, .unavailable(403)) }
        do { _ = try await refused.browse(.featured); XCTFail("A bad key must be reported") } catch { XCTAssertEqual(error as? ThingiverseError, .badKey) }
    }

    func testLicenseDecidesWhetherItMayBeChanged() throws {
        let files = Data(#"[{"id": 5, "name": "body.STL", "size": 10, "download_url": "https://api.thingiverse.com/files/5/download"}, {"id": 6, "name": "notes.pdf", "download_url": "https://api.thingiverse.com/files/6/download"}]"#.utf8)
        func details(_ about: String) throws -> ThingDetails { try Thingiverse.details(about: Data(about.utf8), files: files) }
        XCTAssertEqual(try details(#"{"license": "Creative Commons - Attribution", "allows_derivatives": true}"#).files.map(\.id), [5])
        XCTAssertTrue(try details(#"{"license": "Creative Commons - Attribution", "allows_derivatives": true}"#).mayChange)
        XCTAssertFalse(try details(#"{"license": "Creative Commons - Attribution - No Derivatives", "allows_derivatives": true}"#).mayChange)
        XCTAssertFalse(try details(#"{"license": "Creative Commons - Attribution"}"#).mayChange)
        XCTAssertFalse(try details("{}").mayChange)
    }

    func testFindsModelsWithAThreeMF() async throws {
        let site = Thingiverse(key: "k") { request in
            switch request.url!.path {
            case "/things/1/files": (Data(#"[{"id": 5, "name": "a.stl"}, {"id": 6, "name": "Colors.3MF"}]"#.utf8), 200)
            case "/things/2/files": (Data(#"[{"id": 5, "name": "a.stl"}]"#.utf8), 200)
            case "/things/3/files": (Data(), 404)
            default: (Data(), 429)
            }
        }
        func has(_ id: Int) async throws -> Bool { try await site.hasThreeMF(Thing(id: id, name: "", maker: "", page: URL(string: "https://example.com")!, photo: nil)) }
        let found = [try await has(1), try await has(2), try await has(3)]
        XCTAssertEqual(found, [true, false, false])
        do { _ = try await has(4); XCTFail("A limit must be reported") } catch { XCTAssertEqual(error as? ThingiverseError, .busy) }
    }

    func testKeyOnlyGoesToThingiverse() async throws {
        actor Seen { var requests: [URLRequest] = []; func add(_ request: URLRequest) { requests.append(request) } }
        let seen = Seen()
        let site = Thingiverse(key: " secret\n") { request in await seen.add(request); return (Self.found, 200) }
        _ = try await site.search("baby dragon/é?")
        _ = try await site.photo(at: URL(string: "https://cdn.thingiverse.com/a.jpg")!)
        _ = try await site.download(ThingFile(id: 1, name: "a.stl", bytes: 1, download: URL(string: "https://example.com/a.stl")!))
        let requests = await seen.requests
        XCTAssertEqual(requests[0].url?.absoluteString, "https://api.thingiverse.com/search/baby%20dragon%2F%C3%A9%3F/?page=1&per_page=30&sort=relevant&type=things")
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer secret", nil, nil])
    }

    func testErrors() async {
        for (status, expected) in [(401, ThingiverseError.badKey), (429, .busy), (500, .unavailable(500))] {
            let site = Thingiverse(key: "k") { _ in (Data(), status) }
            do { _ = try await site.search("x"); XCTFail("\(status)") } catch { XCTAssertEqual(error as? ThingiverseError, expected) }
        }
    }

    func testReadsTheMakersPictures() throws {
        let data = Data(#"[{"id":1,"sizes":[{"type":"thumb","size":"large","url":"https://x.com/t.jpg"},{"type":"display","size":"large","url":"http://x.com/a.jpg"}]},{"id":2},{"id":3,"sizes":[{"type":"preview","size":"featured","url":"https://x.com/b.jpg"}]}]"#.utf8)
        XCTAssertEqual(try Thingiverse.pictures(in: data).map(\.absoluteString), ["https://x.com/a.jpg", "https://x.com/b.jpg"])
    }
}
