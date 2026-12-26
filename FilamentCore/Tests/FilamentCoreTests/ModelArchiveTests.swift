import XCTest
@testable import FilamentCore

final class ModelArchiveTests: XCTestCase {
    func testListsAndOpensOnlyModels() throws {
        let box = ModelPart(name: "Box", mesh: .box(.zero, SIMD3(10, 20, 30)), colorName: "Red", hex: "#C12E1F")
        let zip = Zip.write([("files/part 10.STL", STL.write([box])), ("files/part 2.3mf", ThreeMF.write([box], title: "Box")), ("photo.jpg", Data([1])), ("__MACOSX/files/part 2.stl", Data([1])), ("files/.hidden.stl", Data([1]))])
        XCTAssertEqual(try ModelArchive.names(in: zip), ["files/part 2.3mf", "files/part 10.STL"])
        for name in try ModelArchive.names(in: zip) { XCTAssertEqual(try ModelArchive.mesh(named: name, in: zip).bounds?.size, SIMD3(10, 20, 30)) }
        XCTAssertThrowsError(try ModelArchive.mesh(named: "missing.stl", in: zip))
        XCTAssertThrowsError(try ModelArchive.names(in: Data("no zip".utf8)))
        XCTAssertEqual(try ModelArchive.names(in: Zip.write([("a.txt", Data())])), [])
    }
}
