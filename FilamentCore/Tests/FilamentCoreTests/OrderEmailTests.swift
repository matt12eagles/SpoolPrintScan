import XCTest
@testable import FilamentCore

final class OrderEmailTests: XCTestCase {
    let reader = OrderEmailReader()
    let day = Date(timeIntervalSince1970: 1_798_000_000)

    func read(_ from: String, _ subject: String, _ text: String) -> EmailFindings {
        reader.read(OrderEmail(from: from, subject: subject, date: day, text: text))
    }

    func testBambuConfirmation() {
        let found = read("Bambu Lab <noreply@bambulab.com>", "Order #US1234567890 is confirmed", """
        PLA Basic x 3 Black (10101) / Refill / 1kg
        PLA Matte x 4 Matte Charcoal (11101) / Refill / 1kg
        PLA Basic x 1 Jade White (10100) / Filament with spool / 1kg
        Gift PETG Matte x 1 Violet(35702)
        Textured PEI Plate x 1
        """)
        XCTAssertEqual(found.purchases.map(\.filament.color), ["Black", "Charcoal", "Jade White", "Violet"])
        XCTAssertEqual(found.purchases.map(\.quantity), [3, 4, 1, 1])
        XCTAssertEqual(found.purchases.map(\.filament.line), ["PLA Basic", "PLA Matte", "PLA Basic", "PETG Matte"])
        XCTAssertEqual(Set(found.purchases.map(\.orderNumber)), ["US1234567890"])
        XCTAssertEqual(found.purchases[0].status, .ordered)
    }

    func testBambuCodeMissingFromCatalogKeepsTheEmailsWords() {
        let found = read("noreply@bambulab.com", "Order US1234567 is confirmed", "PLA Matte x 2 Matte Moss (99999) / Refill / 1kg")
        XCTAssertEqual(found.purchases[0].filament, Filament(brand: "Bambu Lab", material: "PLA", finish: "Matte", color: "Moss", code: "99999"))
    }

    func testBambuShipmentUsesTimesSignAndNewSender() {
        let found = read("noreply@notify.bambulab.com", "A shipment from order US1234567 is on the way", "PLA Basic × 2 Hot Pink (10204) / Refill / 1kg")
        XCTAssertEqual(found.purchases.map(\.quantity), [2])
        XCTAssertEqual(found.purchases[0].status, .shipped)
        XCTAssertTrue(found.isStatusUpdate)
    }

    func testBambuMysteryBoxGivesRollsWithoutColor() {
        let found = read("noreply@notify.bambulab.com", "Order US1234567 is confirmed", "Beginner PLA Mystery Box x 1\n1kg*4")
        XCTAssertEqual(found.purchases.map(\.quantity), [4])
        XCTAssertTrue(found.purchases[0].needsColor)
    }

    func testBambuMarketingIsIgnored() {
        XCTAssertTrue(read("news@email.bambulab.com", "Your order is confirmed: 20% off", "PLA Basic x 3 Black (10101)").isEmpty)
        XCTAssertTrue(read("noreply@bambulab.com.evil.example", "Order 1234567 is confirmed", "PLA Basic x 3 Black (10101)").isEmpty)
    }

    func testAmazonItemsBelongToTheOrderAboveThem() {
        let found = read("\"Amazon.com\" <auto-confirm@amazon.com>", "Ordered: 2 items", """
        Order # 111-1111111-1111111
        * ELEGOO PLA Filament 1.75mm White 1KG, 3D Printer Filament
        Quantity: 2
        13.99 USD
        Order # 222-2222222-2222222
        * SUNLU PETG Filament 1.75mm, 1kg, Black
        Quantity: 1
        * USB C Cable, Black
        Quantity: 1
        """)
        XCTAssertEqual(found.purchases.map(\.orderNumber), ["111-1111111-1111111", "222-2222222-2222222"])
        XCTAssertEqual(found.purchases.map(\.quantity), [2, 1])
        XCTAssertEqual(found.purchases.map(\.filament.color), ["White", "Black"])
        XCTAssertEqual(found.purchases.map(\.filament.brand), ["ELEGOO", "SUNLU"])
    }

    func testAmazonCategoryBecomesAQuestion() {
        let found = read("auto-confirm@amazon.com", "Ordered: 1 3D Printing Supplies item", "Order # 111-1111111-1111111\n1 3D Printing Supplies\nTotal $20")
        XCTAssertTrue(found.purchases.isEmpty)
        XCTAssertEqual(found.questions.map(\.text), ["3D Printing Supplies"])
    }

    func testAmazonNoise() {
        XCTAssertTrue(read("store-news@amazon.com", "Deals on orders", "ELEGOO PLA Filament 1.75mm White").isEmpty)
        XCTAssertTrue(read("no-reply@amazon.com", "Please review your order", "ELEGOO PLA Filament 1.75mm White").isEmpty)
    }

    func testResellerPutsColorOnTheNextLine() {
        let found = read("PwnCNC <store@pwncnc.example>", "Order #1234 confirmed", "Order #1234\nBambu Lab PLA Basic Filament – 1.75mm, 1kg × 1\nPumpkin Orange (10301) / With spool")
        XCTAssertEqual(found.purchases.map(\.filament.key), ["bambu:10301"])
        XCTAssertEqual(found.purchases.map(\.store), ["PwnCNC"])
    }

    func testMailThatIsNotAnOrder() {
        XCTAssertTrue(read("Shop <news@shop.example>", "New PLA filament colors", "PLA filament 1.75mm Red order now").isEmpty)
    }

    func testTitles() {
        func colors(_ title: String) -> [String] { FilamentTitle.parse(title).map(\.filament.color) }
        func finish(_ title: String) -> String? { FilamentTitle.parse(title).first?.filament.finish }
        XCTAssertEqual(colors("ELEGOO PLA Filament 1.75mm Galaxy Black 1KG"), ["Galaxy Black"])
        XCTAssertEqual(colors("AMOLEN Silk PLA Filament, Dual Color Red Black, 1.75mm 1kg"), ["Red / Black"])
        XCTAssertEqual(finish("AMOLEN Silk PLA Filament, Dual Color Red Black, 1.75mm 1kg"), "Silk dual color")
        XCTAssertEqual(colors("AMOLEN Dual Color PLA Filament 1.75mm Silk Blue Green and Dark Violet 1kg"), ["Blue Green / Dark Violet"])
        XCTAssertEqual(colors("SUNLU PETG Filament 1.75mm 2 Pack, Black+White, 1kg"), ["Black", "White"])
        XCTAssertEqual(colors("AMOLEN Wood PLA Filament 1.75mm Bundle, Walnut, Cherry Wood, Bamboo Wood, Ebony Black Wood, 4 x 200g"), ["Walnut", "Cherry Wood", "Bamboo Wood", "Ebony Black Wood"])
        XCTAssertEqual(FilamentTitle.parse("AMOLEN Wood PLA Filament 1.75mm Bundle, Walnut, Cherry Wood, Bamboo Wood, Ebony Black Wood, 4 x 200g").map(\.grams), [200, 200, 200, 200])
        XCTAssertEqual(FilamentTitle.parse("AMOLEN TPU 95A Filament 1.75mm Transparent Blue 1kg").first?.filament.line, "TPU 95A")
        XCTAssertEqual(colors("ERYONE Silk PLA Filament 1.75mm, Liquid Gold, 1kg"), ["Liquid Gold"])
        XCTAssertEqual(finish("ELEGOO Rapid PLA Plus Filament 1.75mm Black 1kg"), "Rapid PLA Plus")
        XCTAssertEqual(colors("OVERTURE PLA Filament 1.75mm 1kg"), [""])
        XCTAssertTrue(colors("Desiccant for 3D Printer Filament PLA, Orange").isEmpty)
        XCTAssertTrue(colors("SUNLU Filament Dryer for PLA 1.75mm Black").isEmpty)
    }
}
