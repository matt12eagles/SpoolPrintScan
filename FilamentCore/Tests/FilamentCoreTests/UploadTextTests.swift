import XCTest
@testable import FilamentCore

final class UploadTextTests: XCTestCase {
    func testScanWithTextAndColors() {
        let made = UploadText(name: "salt_shaker  scan 2", size: SIMD3(77.6, 71.2, 103), colors: ["Galaxy Black", "Yellow", "Yellow"], isScan: true, text: " Hello ", about: "A gift. ", printer: "P1S")
        XCTAssertEqual(made.title, "Salt shaker scan 2")
        XCTAssertTrue(made.description.hasPrefix("A gift.\n\nScanned from a real object"))
        XCTAssertTrue(made.description.contains("With raised text: “Hello”."))
        XCTAssertTrue(made.description.contains("Size: 78 x 71 x 103 mm"))
        XCTAssertTrue(made.description.contains("Colors: Galaxy Black, Yellow."))
        XCTAssertTrue(made.description.hasSuffix("Set up for a Bambu Lab P1S."))
        XCTAssertEqual(made.tags, ["salt", "shaker", "3d scan", "multicolor"])
        XCTAssertEqual(made.category, "Household")
    }

    func testLittleToGoOn() {
        let made = UploadText(name: " ", size: SIMD3(.nan, 10, .infinity), colors: ["Red"], isScan: false)
        XCTAssertEqual(made.title, "My model")
        XCTAssertEqual(made.description, "Size: 0 x 10 x 0 mm (width, depth, height).\n\nColor: Red.")
        XCTAssertNil(made.category)
        XCTAssertEqual(made.tags, [])
        XCTAssertEqual(UploadText(name: "Dragons", size: .one, colors: [], isScan: false).category, "Toys and games")
    }
}
