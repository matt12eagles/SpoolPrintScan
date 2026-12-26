import XCTest
@testable import FilamentCore

final class LedgerTests: XCTestCase {
    let reader = OrderEmailReader()
    let now = Date(timeIntervalSince1970: 1_798_100_000)

    func bambu(_ subject: String, _ text: String, daysAgo: Double = 0) -> EmailFindings {
        reader.read(OrderEmail(from: "noreply@bambulab.com", subject: subject, date: now - daysAgo * 86_400, text: text))
    }

    func testOneOrderInFourEmailsCountsOnce() {
        var ledger = Ledger()
        let line = "PLA Basic x 3 Black (10101) / Refill / 1kg"
        ledger.apply(bambu("Order US1234567 is confirmed", line, daysAgo: 6))
        ledger.apply(bambu("A shipment from order US1234567 is on the way", "PLA Basic × 1 Black (10101) / Refill / 1kg", daysAgo: 5))
        XCTAssertEqual(ledger.onTheWay(asOf: now).map(\.rolls), [3])
        XCTAssertTrue(ledger.shelf(asOf: now).isEmpty)
        ledger.apply(bambu("Order US1234567 has been successfully delivered", "PLA Basic × 2 Black (10101) / Refill / 1kg", daysAgo: 1))
        ledger.apply(bambu("Order US1234567 is confirmed", line, daysAgo: 6))
        XCTAssertEqual(ledger.shelf(asOf: now).map(\.rolls), [3])
        XCTAssertTrue(ledger.onTheWay(asOf: now).isEmpty)
    }

    func testOldOrderWithoutDeliveryEmailIsOnTheShelf() {
        var ledger = Ledger()
        ledger.apply(bambu("Order US1234567 is confirmed", "PLA Basic x 1 Black (10101) / Refill / 1kg", daysAgo: 60))
        XCTAssertEqual(ledger.shelf(asOf: now).count, 1)
    }

    func testCancelledOrderDisappears() {
        var ledger = Ledger()
        ledger.apply(bambu("Order US1234567 is confirmed", "PLA Basic x 1 Black (10101) / Refill / 1kg"))
        ledger.apply(bambu("Order US1234567 is cancelled", "PLA Basic x 1 Black (10101) / Refill / 1kg"))
        XCTAssertTrue(ledger.onTheWay(asOf: now).isEmpty && ledger.shelf(asOf: now).isEmpty)
    }

    func testNamingMysteryRollsSurvivesAnotherScan() {
        var ledger = Ledger()
        let confirmation = bambu("Order US1234567 is confirmed", "Beginner PLA Mystery Box x 1\n1kg*4")
        ledger.apply(confirmation)
        let id = ledger.purchases[0].id
        let turquoise = ColorCatalog.bambu.entry(code: "10605")!.filament
        ledger.nameColor(ofPurchase: id, as: turquoise)
        ledger.nameColor(ofPurchase: id, as: turquoise)
        ledger.apply(confirmation)
        XCTAssertEqual(ledger.onTheWay(asOf: now).map(\.rolls).sorted(), [2, 2])
        ledger.nameColor(ofPurchase: id, as: turquoise)
        ledger.nameColor(ofPurchase: id, as: ColorCatalog.bambu.entry(code: "10101")!.filament)
        ledger.apply(bambu("Order US1234567 has been successfully delivered", "Beginner PLA Mystery Box x 1\n1kg*4"))
        XCTAssertEqual(ledger.shelf(asOf: now).map(\.rolls).sorted(), [1, 3])
        XCTAssertFalse(ledger.purchases.contains(where: \.needsColor))
    }

    func testUsingUpRolls() {
        var ledger = Ledger()
        let black = ColorCatalog.bambu.entry(code: "10101")!.filament
        ledger.add(black, rolls: 2, on: now)
        ledger.setLeft(10, for: black)
        ledger.useUpRoll(of: black)
        XCTAssertEqual(ledger.shelf(asOf: now).map(\.rolls), [1])
        XCTAssertNil(ledger.shelf(asOf: now)[0].percentLeft)
        ledger.setLeft(10, for: black)
        XCTAssertTrue(ledger.shelf(asOf: now)[0].isLow)
        ledger.useUpRoll(of: black)
        ledger.useUpRoll(of: black)
        ledger.add(black, on: now)
        XCTAssertEqual(ledger.shelf(asOf: now).map(\.rolls), [1])
    }

    func testImportThenScanDoesNotDouble() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/inventory", withExtension: "json"))
        let data = try Data(contentsOf: url)
        var ledger = Ledger()
        XCTAssertEqual(try ledger.importInventory(data), 9)
        XCTAssertEqual(try ledger.importInventory(data), 0)
        XCTAssertEqual(ledger.questions.count, 1)
        let march = ISO8601DateFormatter().date(from: "2026-03-02T21:00:00Z")!
        ledger.apply(reader.read(OrderEmail(from: "noreply@bambulab.com", subject: "Order US1234567 is confirmed", date: march, text: "PLA Matte x 4 Matte Charcoal (11101) / Refill / 1kg")))
        XCTAssertEqual(ledger.shelf(asOf: now).first { $0.filament.code == "11101" }?.rolls, 4)
        XCTAssertEqual(ledger.purchases.count, 3)
    }

    func testSettledQuestionIsNotAskedAgain() {
        var ledger = Ledger()
        let findings = reader.read(OrderEmail(from: "auto-confirm@amazon.com", subject: "Ordered", date: now, text: "Order # 111-1111111-1111111\n1 3D Printing Supplies"))
        ledger.apply(findings)
        ledger.settle(ledger.questions[0])
        ledger.apply(findings)
        XCTAssertTrue(ledger.questions.isEmpty)
    }

    func testSavedLedgerLoadsTheSame() throws {
        var ledger = Ledger()
        ledger.apply(bambu("Order US1234567 is confirmed", "PLA Basic x 1 Black (10101) / Refill / 1kg"))
        XCTAssertEqual(try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger)), ledger)
    }

    func testRejectedPurchaseStaysOut() {
        var ledger = Ledger()
        let email = bambu("Order US1234567 is confirmed", "PLA Basic x 1 Black (10101) / Refill / 1kg")
        ledger.apply(email)
        ledger.reject(ledger.purchases[0])
        XCTAssertTrue(ledger.apply(email).isEmpty)
        XCTAssertTrue(ledger.purchases.isEmpty)
    }
}
