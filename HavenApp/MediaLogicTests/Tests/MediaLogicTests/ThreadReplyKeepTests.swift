import XCTest
@testable import MediaLogic

final class ThreadReplyKeepTests: XCTestCase {
    private func note(_ id: String) -> FeedNote {
        FeedNote(id: id, pubkey: String(repeating: "a", count: 64), content: id, createdAt: Date(), tags: [["e", "root"]], kind: 1)
    }

    func testAddsNewRepliesInArrivalOrder() {
        let kept = ThreadReplyKeep.merged([], adding: [note("a"), note("b")])
        XCTAssertEqual(kept.map(\.id), ["a", "b"])
    }

    func testSkipsRepliesAlreadyKeptAndDuplicatesInTheBatch() {
        let kept = ThreadReplyKeep.merged([note("a")], adding: [note("b"), note("a"), note("b"), note("c")])
        XCTAssertEqual(kept.map(\.id), ["a", "b", "c"])
    }

    /// The point of the keep: the page's copy does not depend on the shared
    /// feed, so emptying the feed (an account switch) leaves it whole.
    func testKeptCopySurvivesTheFeedBeingSwapped() {
        var feed = [note("a"), note("b")]
        let kept = ThreadReplyKeep.merged([], adding: feed)
        feed.removeAll()
        XCTAssertTrue(feed.isEmpty)
        XCTAssertEqual(kept.map(\.id), ["a", "b"])
    }
}
