import XCTest
@testable import MediaLogic

/// NV_FIRST_RUN_APPLE_2026_12_03 cause 6: "from people you follow or your
/// network" showed under "Unfiltered: people you don't know yet".
final class HashtagFeedEmptyTextTests: XCTestCase {
    func testUnfilteredNeverSaysFollowsOrNetwork() {
        XCTAssertEqual(HashtagFeedEmptyText.empty(everyone: false, screened: true), "No posts in your hashtags yet")
        XCTAssertFalse(HashtagFeedEmptyText.pointsAtShield(everyone: false, screened: true))
    }

    func testOtherScopesKeepTheirWords() {
        XCTAssertEqual(HashtagFeedEmptyText.empty(everyone: true, screened: false), "No posts in your hashtags yet")
        XCTAssertEqual(HashtagFeedEmptyText.empty(everyone: false, screened: false),
                       "No posts in your hashtags from people you follow or your network yet")
        XCTAssertTrue(HashtagFeedEmptyText.pointsAtShield(everyone: false, screened: false))
        XCTAssertFalse(HashtagFeedEmptyText.pointsAtShield(everyone: true, screened: false))
    }
}
