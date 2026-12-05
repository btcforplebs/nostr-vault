import XCTest
@testable import MediaLogic

/// V-A13: reaching the bottom while a fetch runs must still page older.
final class VaultBottomPagingTests: XCTestCase {
    func testBottomDuringAFetchPagesWhenItEnds() {
        var paging = VaultBottomPaging()
        XCTAssertEqual(paging.reachedBottom(shown: 40, cap: 50, fetching: true), .wait)
        XCTAssertTrue(paging.fetchEnded())
        // Asked once: a second fetch ending asks nothing.
        XCTAssertFalse(paging.fetchEnded())
    }

    func testBottomWithNothingRunningFetchesNow() {
        var paging = VaultBottomPaging()
        XCTAssertEqual(paging.reachedBottom(shown: 40, cap: 50, fetching: false), .fetchOlder)
        XCTAssertFalse(paging.fetchEnded())
    }

    func testMoreReadShowsFirst() {
        var paging = VaultBottomPaging()
        XCTAssertEqual(paging.reachedBottom(shown: 50, cap: 50, fetching: true), .showMore)
        XCTAssertFalse(paging.fetchEnded())
    }

    func testResetDropsTheWaitingAsk() {
        var paging = VaultBottomPaging()
        _ = paging.reachedBottom(shown: 10, cap: 50, fetching: true)
        paging.reset()
        XCTAssertFalse(paging.fetchEnded())
    }
}
