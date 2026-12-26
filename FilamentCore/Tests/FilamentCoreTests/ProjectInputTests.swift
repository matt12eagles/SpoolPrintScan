import XCTest
@testable import FilamentCore

final class ProjectInputTests: XCTestCase {
    private let red = Paint.Roll(colorName: "Red", hex: "#C12E1F"), white = Paint.Roll(colorName: "Jade White", hex: "#FFFFFF"), black = Paint.Roll(colorName: "Black", hex: "#000000")

    func testJoinsPartsAndSharesRolls() throws {
        let box = Mesh.box(SIMD3(0, 0, 5), SIMD3(10, 10, 15)), text = Mesh.box(SIMD3(2, 2, 14), SIMD3(8, 8, 17))
        // Areas 0 and 2 print in the same roll.
        let paint = Paint(areas: (0..<12).map { UInt8($0 % 3) }, rolls: [red, white, red])
        let made = try ProjectInput(name: "Shaker", parts: [ModelPart(name: "Model", mesh: box, colorName: "Red", hex: red.hex, paint: paint), ModelPart(name: "Text", mesh: text, colorName: "Jade White", hex: "#ffffff")])
        XCTAssertEqual(made.rolls, [red, white])
        XCTAssertEqual(made.colors, (0..<12).map { $0 % 3 == 1 ? 1 : 0 } + Array(repeating: 1, count: 12))
        XCTAssertEqual(made.triangles.count, 24)
        XCTAssertEqual(made.triangles.map { $0.max() }.max(), UInt32(made.points.count - 1))
        XCTAssertEqual(made.points.map(\.z).min(), 0)
        XCTAssertEqual(made.size, SIMD3(10, 10, 12))
    }

    func testSaysWhatIsWrong() {
        XCTAssertThrowsError(try ProjectInput(name: "", parts: [])) { XCTAssertEqual($0 as? ProjectInput.Problem, .empty) }
        let many = (0..<17).map { ModelPart(name: "\($0)", mesh: .box(.zero, .one), colorName: "Color \($0)", hex: String(format: "#%06X", $0)) }
        XCTAssertThrowsError(try ProjectInput(name: "", parts: many)) { XCTAssertEqual($0 as? ProjectInput.Problem, .tooManyColors(17)) }
        XCTAssertEqual(try ProjectInput(name: "", parts: Array(many.prefix(16))).rolls.count, 16)
    }
}
