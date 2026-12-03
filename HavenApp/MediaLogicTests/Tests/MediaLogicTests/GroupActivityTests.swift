import XCTest
@testable import MediaLogic

/// "Active recently": posted in the last 10 minutes, newest first, each once, never you.
final class GroupActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100_000)

    func testOnlyTheLastTenMinutesNewestFirst() {
        let posts = [(pubkey: "a", createdAt: 100_000 - 601), (pubkey: "b", createdAt: 100_000 - 600),
                     (pubkey: "c", createdAt: 100_000 - 5), (pubkey: "b", createdAt: 100_000 - 1)]
        XCTAssertEqual(GroupActivity.activeRecently(posts, me: "me", now: now), ["b", "c"])
    }

    func testNeverYourself() {
        let posts = [(pubkey: "ME", createdAt: 100_000), (pubkey: "x", createdAt: 100_000)]
        XCTAssertEqual(GroupActivity.activeRecently(posts, me: "me", now: now), ["x"])
    }

    func testNobodyIsEmpty() {
        XCTAssertEqual(GroupActivity.activeRecently([], me: "me", now: now), [])
    }
}
