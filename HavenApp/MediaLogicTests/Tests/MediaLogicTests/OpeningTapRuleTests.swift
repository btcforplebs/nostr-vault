import XCTest
@testable import MediaLogic

/// The second tap on a feed post while the first one's spring opens it.
final class OpeningTapRuleTests: XCTestCase {
    func testOnlyTheOpeningSpringCounts() {
        XCTAssertTrue(OpeningTapRule.allows(scrollIsOurs: true, tapMoveLeft: 0.2))
        // A jump to the top is ours too, but no tap is opening anything.
        XCTAssertFalse(OpeningTapRule.allows(scrollIsOurs: true, tapMoveLeft: 0))
        // The reader flicked the list on the way.
        XCTAssertFalse(OpeningTapRule.allows(scrollIsOurs: false, tapMoveLeft: 0.2))
    }

    func testOnlyAShortStillTapOpens() {
        func opens(_ allowed: Bool, _ press: Double, _ travel: CGFloat) -> Bool {
            OpeningTapRule.opens(allowedAtDown: allowed, press: press, travel: travel, maxTravel: 2)
        }
        XCTAssertTrue(opens(true, 0.1, 0))
        XCTAssertFalse(opens(true, 0.6, 0), "a press that stops the move")
        XCTAssertFalse(opens(true, 0.1, 9), "a slide")
        XCTAssertFalse(opens(false, 0.1, 0))
    }
}
