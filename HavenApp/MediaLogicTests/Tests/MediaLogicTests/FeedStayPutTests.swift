import XCTest
@testable import MediaLogic

/// The Feed never moves the reader on its own (Logen 2026-11-04).
final class FeedStayPutTests: XCTestCase {
    func testLoadEndJumpsOnlyAtTop() {
        XCTAssertTrue(FeedStayPut.scrollsToTopAfterLoad(isAtTop: true))
        XCTAssertFalse(FeedStayPut.scrollsToTopAfterLoad(isAtTop: false), "3-4 posts down: stay there")
    }

    func testAutoLoadNoLongerWaitsForTheTop() {
        XCTAssertTrue(FeedStayPut.autoLoads(enabled: true, waiting: 3, isLoading: false, postOpen: false))
        XCTAssertFalse(FeedStayPut.autoLoads(enabled: false, waiting: 3, isLoading: false, postOpen: false))
        XCTAssertFalse(FeedStayPut.autoLoads(enabled: true, waiting: 0, isLoading: false, postOpen: false))
        XCTAssertFalse(FeedStayPut.autoLoads(enabled: true, waiting: 3, isLoading: true, postOpen: false))
        XCTAssertFalse(FeedStayPut.autoLoads(enabled: true, waiting: 3, isLoading: false, postOpen: true))
    }

    func testBelowTheTopKeepsThePostBeingRead() {
        XCTAssertTrue(FeedStayPut.keepsReading(isAtTop: false))
        XCTAssertFalse(FeedStayPut.keepsReading(isAtTop: true))
    }

    func testNewPostsDropInOnlyAtTheTop() {
        XCTAssertTrue(FeedStayPut.dropsIn(isAtTop: true))
        XCTAssertFalse(FeedStayPut.dropsIn(isAtTop: false), "scrolled down: today's behaviour, nothing moves")
    }

    /// Logen 2026-11-28: at the top with Auto-load on, no pill; new posts land at the top.
    func testNewPostsPillFourCases() {
        XCTAssertFalse(FeedStayPut.showsNewPostsPill(pillSetting: true, waiting: 3, autoLoad: true, isAtTop: true),
                       "top + auto-load on: never a pill")
        XCTAssertTrue(FeedStayPut.showsNewPostsPill(pillSetting: true, waiting: 3, autoLoad: false, isAtTop: true),
                      "top + auto-load off: pill as today")
        XCTAssertTrue(FeedStayPut.showsNewPostsPill(pillSetting: true, waiting: 3, autoLoad: true, isAtTop: false),
                      "scrolled + auto-load on: pill as today")
        XCTAssertTrue(FeedStayPut.showsNewPostsPill(pillSetting: true, waiting: 3, autoLoad: false, isAtTop: false),
                      "scrolled + auto-load off: pill as today")
    }

    func testNewPostsPillNeedsWaitingPostsAndTheSetting() {
        XCTAssertFalse(FeedStayPut.showsNewPostsPill(pillSetting: true, waiting: 0, autoLoad: false, isAtTop: false))
        XCTAssertFalse(FeedStayPut.showsNewPostsPill(pillSetting: false, waiting: 3, autoLoad: false, isAtTop: false))
    }
}
