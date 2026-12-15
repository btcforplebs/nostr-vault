import XCTest
@testable import MediaLogic

/// The Messages tab's Live badge and the group row's "Live · N" pill (GroupLive).
final class GroupLiveTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    func testPillShowsCountOnlyWhenSomeoneIsIn() {
        XCTAssertNil(GroupLive.pill(nil))
        XCTAssertNil(GroupLive.pill([]))
        XCTAssertEqual(GroupLive.pill([a]), "Live · 1")
        XCTAssertEqual(GroupLive.pill([a, b]), "Live · 2")
    }

    func testAnyCountsJoinedGroupsOnly() {
        XCTAssertFalse(GroupLive.any(joined: ["g1"], participants: ["g1": [], "preview": [a]]))
        XCTAssertTrue(GroupLive.any(joined: ["g1", "g2"], participants: ["g2": [a]]))
        // The room empties: the badge clears.
        XCTAssertFalse(GroupLive.any(joined: ["g1", "g2"], participants: ["g2": []]))
        XCTAssertFalse(GroupLive.any(joined: [String](), participants: ["g2": [a]]))
    }

    func testSpoken() {
        XCTAssertEqual(GroupLive.spoken(1), "Voice room live, 1 person")
        XCTAssertEqual(GroupLive.spoken(3), "Voice room live, 3 people")
        XCTAssertEqual(GroupLive.tabValue(unread: true, live: true), "New activity, Voice room live")
        XCTAssertEqual(GroupLive.tabValue(unread: false, live: true), "Voice room live")
        XCTAssertEqual(GroupLive.tabValue(unread: false, live: false), "")
    }
}
