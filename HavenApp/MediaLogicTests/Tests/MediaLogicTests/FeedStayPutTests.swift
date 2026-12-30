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

    /// An open post keeps its place on screen through a regroup: also when the
    /// reader is half way down it, not when less than half of what fits on
    /// screen shows, or at the top.
    func testAnOpenPostOnScreenIsHeld() {
        func held(_ top: CGFloat, atTop: Bool = false) -> Bool {
            FeedStayPut.holdsOpenPost(top: top, height: 900, viewportHeight: 780, isAtTop: atTop)
        }
        XCTAssertTrue(held(10))
        XCTAssertTrue(held(-500))
        XCTAssertTrue(held(380))
        XCTAssertFalse(held(-600), "300 of the 780 that fit")
        XCTAssertFalse(held(400))
        XCTAssertFalse(held(-900))
        XCTAssertFalse(held(780))
        XCTAssertFalse(held(10, atTop: true))
        XCTAssertFalse(FeedStayPut.holdsOpenPost(top: 748, height: 330, viewportHeight: 780, isAtTop: false))
        XCTAssertFalse(FeedStayPut.holdsOpenPost(top: -306, height: 330, viewportHeight: 780, isAtTop: false))
        XCTAssertTrue(FeedStayPut.holdsOpenPost(top: -150, height: 330, viewportHeight: 780, isAtTop: false))
    }

    /// A jump to the top from the top starts no scroll: one that has nowhere
    /// to go never ends, and post taps were dropped while it seemed to run.
    func testAJumpToTheTopOnlyScrollsAListThatIsNotThere() {
        XCTAssertFalse(FeedStayPut.scrollsToTop(offset: 0))
        XCTAssertFalse(FeedStayPut.scrollsToTop(offset: 0.3))
        XCTAssertTrue(FeedStayPut.scrollsToTop(offset: 8), "at the top for the pill, but not on its edge")
        XCTAssertTrue(FeedStayPut.scrollsToTop(offset: 4000))
        XCTAssertTrue(FeedStayPut.scrollsToTop(offset: nil), "an OS that doesn't report the list's place")
    }
}
