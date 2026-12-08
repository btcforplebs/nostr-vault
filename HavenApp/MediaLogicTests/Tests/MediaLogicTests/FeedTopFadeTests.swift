import XCTest
@testable import MediaLogic

/// The soft fade behind the iPhone feed's top pills.
final class FeedTopFadeTests: XCTestCase {
    /// Every feed shows it on the iPhone; the iPad's floating bar has its
    /// own edge.
    func testShownOnTheIPhoneNotUnderTheFloatingBar() {
        XCTAssertTrue(FeedTopFade.shows(floatingBar: false))
        XCTAssertFalse(FeedTopFade.shows(floatingBar: true))
    }
}
