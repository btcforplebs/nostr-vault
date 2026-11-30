import XCTest
@testable import MediaLogic

/// Likes saved for one account must never show as another account's.
final class InteractionStateAccountTests: XCTestCase {
    private func decode(_ json: String) throws -> EngagementTracker.InteractionState {
        try JSONDecoder().decode(EngagementTracker.InteractionState.self, from: Data(json.utf8))
    }

    func testStampedStateIsOnlyItsOwnAccounts() throws {
        let saved = EngagementTracker.InteractionState(likedEventIds: ["a"], zappedEventIds: [:], account: "npub1second")
        let state = try decode(String(data: JSONEncoder().encode(saved), encoding: .utf8)!)
        XCTAssertEqual(state.account, "npub1second")
        XCTAssertTrue(EngagementTracker.accepts(state, forKey: "npub1second"))
        XCTAssertFalse(EngagementTracker.accepts(state, forKey: "npub1other"))
        XCTAssertFalse(EngagementTracker.accepts(state, forKey: "owner"))
    }

    /// Files from before the stamp may hold another account's likes (a late
    /// account switch saved one account's set under the next), so none is
    /// trusted, the owner's included.
    func testUnstampedStateIsNotTrusted() throws {
        let state = try decode(#"{"likedEventIds":["a"],"zappedEventIds":{}}"#)
        XCTAssertNil(state.account)
        XCTAssertEqual(state.likedEventIds, ["a"])
        XCTAssertFalse(EngagementTracker.accepts(state, forKey: "owner"))
        XCTAssertFalse(EngagementTracker.accepts(state, forKey: "npub1second"))
    }

    /// Reposts belong to the account that made them: A's reposts must not
    /// show as B's after a switch (Logen, iOS 75).
    func testRepostsAreSavedPerAccount() throws {
        let a = "npub1reposttesta", b = "npub1reposttestb"
        defer {
            for key in [a, b] { try? FileManager.default.removeItem(at: EngagementTracker.interactionStateURL(forKey: key)) }
        }
        let saved = EngagementTracker.InteractionState(
            likedEventIds: [], zappedEventIds: [:], repostedEventIds: ["note1"], account: a)
        try JSONEncoder().encode(saved).write(to: EngagementTracker.interactionStateURL(forKey: a))

        XCTAssertEqual(EngagementTracker.loadInteractionState(forKey: a).repostedEventIds, ["note1"])
        XCTAssertEqual(EngagementTracker.loadInteractionState(forKey: b).repostedEventIds, [])
    }

    /// Files written before reposts were saved start with none.
    func testOldFileHasNoReposts() throws {
        let state = try decode(#"{"likedEventIds":["a"],"zappedEventIds":{},"account":"owner"}"#)
        XCTAssertEqual(state.repostedEventIds, [])
    }
}
