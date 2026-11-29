import XCTest
@testable import MediaLogic

final class RelayListAgeTests: XCTestCase {
    private let day = RelayListAge.maxAge
    private let now: TimeInterval = 1_800_000_000

    func testMissingListAskedOncePerSession() {
        XCTAssertTrue(RelayListAge.needsFetch(hasList: false, checkedAt: nil, askedAt: nil, now: now))
        XCTAssertFalse(RelayListAge.needsFetch(hasList: false, checkedAt: nil, askedAt: now - 3 * day, now: now))
    }

    func testFreshListNotAsked() {
        XCTAssertFalse(RelayListAge.needsFetch(hasList: true, checkedAt: now - day + 60, askedAt: nil, now: now))
    }

    func testDayOldListAsked() {
        XCTAssertTrue(RelayListAge.needsFetch(hasList: true, checkedAt: now - day, askedAt: nil, now: now))
    }

    func testListFromOlderCacheAsked() {
        // Loaded from disk with no check time: asked once.
        XCTAssertTrue(RelayListAge.needsFetch(hasList: true, checkedAt: nil, askedAt: nil, now: now))
        XCTAssertFalse(RelayListAge.needsFetch(hasList: true, checkedAt: nil, askedAt: now - 60, now: now))
    }

    func testUnansweredAskWaitsADay() {
        XCTAssertFalse(RelayListAge.needsFetch(hasList: true, checkedAt: now - 2 * day, askedAt: now - day + 60, now: now))
        XCTAssertTrue(RelayListAge.needsFetch(hasList: true, checkedAt: now - 2 * day, askedAt: now - day, now: now))
    }
}
