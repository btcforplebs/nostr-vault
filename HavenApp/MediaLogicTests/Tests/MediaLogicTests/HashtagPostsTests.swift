import XCTest
@testable import MediaLogic

private struct TagNote: ThreadGroupable {
    let id: String
    var parentEventId: String?
    var authorPubkey = "alice"
    var createdAt = Date(timeIntervalSince1970: 0)
    var tags: [[String]] = []
}

/// The Hashtags feed holds its posts still while the list moves.
@MainActor
final class HashtagPostsTests: XCTestCase {
    private var clock: CFTimeInterval = 100
    private lazy var stage = MotionStage(now: { [unowned self] in clock })
    private lazy var hold = HashtagPostsHold<TagNote>(stage: stage)

    private func notes(_ ids: String...) -> [TagNote] { ids.map { TagNote(id: $0) } }
    private func thread(_ ids: String..., at time: Double = 0) -> FeedThread<TagNote> {
        let entries = ids.enumerated().map { FeedThreadEntry(note: TagNote(id: $1), depth: $0 == 0 ? 0 : 1) }
        return FeedThread(rootId: ids[0], root: entries[0].note, entries: entries, latestActivity: Date(timeIntervalSince1970: time))
    }

    private func show(_ posts: HashtagPosts<TagNote>, paging: HashtagSection? = nil) async {
        hold.changed(paging: paging) { posts }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    func testAtRestPostsAreShownAtOnce() async {
        await show(HashtagPosts(others: notes("b")))
        await show(HashtagPosts(others: notes("a", "b")))
        XCTAssertEqual(hold.shown.others.map(\.id), ["a", "b"])
    }

    func testUnderAFingerPostsWaitAndTheNewestAreShownOnce() async {
        await show(HashtagPosts(others: notes("c")))
        stage.finger(down: true)
        await show(HashtagPosts(others: notes("b", "c")))
        await show(HashtagPosts(others: notes("a", "b", "c")))
        XCTAssertEqual(hold.shown.others.map(\.id), ["c"])
        stage.finger(down: false)
        XCTAssertEqual(hold.shown.others.map(\.id), ["a", "b", "c"])
    }

    /// The first posts, and another hashtag, have nothing to keep still.
    func testAnEmptyFeedNeverWaits() async {
        stage.finger(down: true)
        await show(HashtagPosts(others: notes("a")))
        XCTAssertEqual(hold.shown.others.map(\.id), ["a"])
        await show(HashtagPosts())
        XCTAssertTrue(hold.shown.isEmpty)
    }

    func testAnOlderPageGoesOnUnderTheLastPostMeanwhile() async {
        await show(HashtagPosts(follows: notes("f"), others: notes("b", "c")))
        stage.finger(down: true)
        await show(HashtagPosts(follows: notes("f", "g"), others: notes("a", "b", "c", "d")), paging: .others)
        XCTAssertEqual(hold.shown.others.map(\.id), ["b", "c", "d"], "a waits")
        XCTAssertEqual(hold.shown.follows.map(\.id), ["f"], "it would push the section being read")
        stage.finger(down: false)
        XCTAssertEqual(hold.shown.others.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(hold.shown.follows.map(\.id), ["f", "g"])
    }

    /// A new reply moves the last card up: a newer one never goes under it.
    func testOnlyOlderConversationsGoOnUnderACardThatMovedUp() async {
        await show(HashtagPosts(others: notes("a", "c"), threads: [thread("a"), thread("c")]))
        stage.finger(down: true)
        await show(HashtagPosts(others: notes("c1", "new", "a", "c", "old"),
                                threads: [thread("c", "c1"), thread("new"), thread("a"), thread("old")]), paging: .others)
        XCTAssertEqual(hold.shown.threads.map(\.rootId), ["a", "c", "old"])
    }

    /// With a reply in every card shown, a new one comes right after them.
    func testANewerConversationWaitsWhenEveryCardMovedUp() async {
        await show(HashtagPosts(others: notes("a", "b"), threads: [thread("a", at: 9), thread("b", at: 8)]))
        stage.finger(down: true)
        var new = HashtagPosts(others: notes("a", "b", "new", "old"),
                               threads: [thread("b", at: 12), thread("a", at: 11), thread("new", at: 10), thread("old", at: 1)])
        await show(new, paging: .others)
        XCTAssertEqual(hold.shown.threads.map(\.rootId), ["a", "b", "old"])

        hold.showNow { HashtagPosts(others: self.notes("a", "b"), threads: [self.thread("a", at: 9), self.thread("b", at: 8)]) }
        new.isRanked = true
        await show(new, paging: .others)
        XCTAssertEqual(hold.shown.threads.map(\.rootId), ["a", "b", "new", "old"], "a ranked feed goes by its own order")
    }

    func testOlderConversationsNeverShowAPostTwice() async {
        await show(HashtagPosts(others: notes("a", "b"), threads: [thread("a"), thread("b")]))
        stage.finger(down: true)
        // "b" turns out to answer "r", which came with the older page.
        await show(HashtagPosts(others: notes("a", "b", "c", "r"), threads: [thread("a"), thread("b"), thread("r", "b"), thread("c")]),
                   paging: .others)
        XCTAssertEqual(hold.shown.threads.map(\.rootId), ["a", "b", "c"])
    }
}
