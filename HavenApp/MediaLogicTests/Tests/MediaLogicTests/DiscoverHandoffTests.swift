import XCTest
@testable import MediaLogic

/// Apple-7 (first-run report 12-03): the Feeds tutorial and the notification
/// ask landed on Discover at once, over a blank screen. They wait for its
/// first posts now, as web does.
final class DiscoverHandoffTests: XCTestCase {
    func testNothingStartsBeforeDiscoverHasRows() {
        var h = DiscoverHandoff()
        h.open(next: .feeds)
        XCTAssertTrue(h.holds)
        XCTAssertNil(h.rowsShown(0, onDiscover: true))
        XCTAssertTrue(h.holds, "an empty Discover keeps the tutorial and the ask back")
    }

    func testRowsInAnotherFeedDontCount() {
        var h = DiscoverHandoff()
        h.open(next: .feeds)
        XCTAssertNil(h.rowsShown(20, onDiscover: false))
        XCTAssertTrue(h.holds)
    }

    func testFirstDiscoverRowsReleaseTheTutorialOnce() {
        var h = DiscoverHandoff()
        h.open(next: .feeds)
        XCTAssertEqual(h.rowsShown(3, onDiscover: true), .feeds)
        XCTAssertFalse(h.holds)
        XCTAssertNil(h.rowsShown(9, onDiscover: true), "only once")
    }

    func testNoNextTutorialStillHoldsTheAskUntilRows() {
        var h = DiscoverHandoff()
        h.open(next: nil)
        XCTAssertTrue(h.holds)
        XCTAssertNil(h.rowsShown(2, onDiscover: true))
        XCTAssertFalse(h.holds)
    }

    func testHeldBlocksPageTutorialsAndTheNotificationAsk() {
        // TutorialCenter.held = handoff.holds; the ask reads it as busy.
        XCTAssertEqual(NotificationAsk.action(undecided: true, inApp: true, busy: true, quietFor: 60), .wait)
    }

    func testCancelDropsTheWait() {
        var h = DiscoverHandoff()
        h.open(next: .feeds)
        h.cancel()
        XCTAssertFalse(h.holds)
        XCTAssertNil(h.rowsShown(5, onDiscover: true))
    }
}
