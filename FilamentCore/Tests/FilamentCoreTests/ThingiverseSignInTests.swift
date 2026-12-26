import XCTest
@testable import FilamentCore

final class ThingiverseSignInTests: XCTestCase {
    private let signIn = ThingiverseSignIn(client: "abc123", callback: "spoolprintscan://thingiverse", mark: "m-1")

    func testAsksForATokenWithoutASecret() {
        XCTAssertEqual(signIn.page.absoluteString, "https://www.thingiverse.com/login/oauth/authorize?client_id=abc123&redirect_uri=spoolprintscan://thingiverse&response_type=token&state=m-1")
    }

    func testReadsTheAnswer() throws {
        func token(_ text: String) throws -> String { try signIn.token(in: URL(string: "spoolprintscan://thingiverse" + text)!) }
        XCTAssertEqual(try token("#access_token=t0k%2Ben&token_type=Bearer&state=m-1"), "t0k+en")
        XCTAssertEqual(try token("?access_token=token"), "token")
        XCTAssertThrowsError(try token("#access_token=token&state=other")) { XCTAssertEqual($0 as? ThingiverseSignIn.Problem, .unreadable) }
        XCTAssertThrowsError(try token("?error=access_denied")) { XCTAssertEqual($0 as? ThingiverseSignIn.Problem, .refused) }
        XCTAssertThrowsError(try token("")) { XCTAssertEqual($0 as? ThingiverseSignIn.Problem, .unreadable) }
    }

    func testRefusesATokenForAnotherApp() {
        XCTAssertTrue(signIn.isOurs(Data(#"{"audience": "abc123"}"#.utf8)))
        XCTAssertFalse(signIn.isOurs(Data(#"{"audience": "other"}"#.utf8)))
        XCTAssertFalse(signIn.isOurs(Data("no answer".utf8)))
        let request = signIn.question(about: "a+b&c")
        XCTAssertEqual(request.httpBody, Data("access_token=a%2Bb%26c".utf8))
        XCTAssertEqual(request.httpMethod, "POST")
    }
}
