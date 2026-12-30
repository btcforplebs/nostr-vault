import XCTest
@testable import MediaLogic

final class WebSideTests: XCTestCase {
    func testStaysOnTheSideYouLeft() {
        for side in WebSide.allCases { XCTAssertEqual(WebSide.restored(side.rawValue), side) }
        XCTAssertEqual(WebSide.allCases.map(\.rawValue), ["trust", "relays"])
    }

    func testStartsOnTheWebOfTrust() {
        XCTAssertEqual(WebSide.restored(nil), .trust)
        XCTAssertEqual(WebSide.restored("something newer"), .trust)
    }

    func testFlipGoesThereAndBack() {
        XCTAssertEqual(WebSide.trust.other, .relays)
        XCTAssertEqual(WebSide.relays.other, .trust)
    }

    func testNames() {
        XCTAssertEqual(WebSide.allCases.map(\.label), ["WoT", "WoR"])
        XCTAssertEqual(WebSide.allCases.map(\.spoken), ["Web of trust", "Web of relays"])
    }
}
