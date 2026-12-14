import XCTest
@testable import MediaLogic

/// Stands in for `FeedNote` so the thread tree can be tested without a relay,
/// a service, or a view.
private struct TestNote: ThreadGroupable {
    let id: String
    let authorPubkey: String
    let createdAt: Date
    let parentEventId: String?
    let tags: [[String]]

    init(_ id: String, at seconds: TimeInterval, parent: String? = nil, root: String? = nil, author: String = "alice") {
        self.id = id
        self.authorPubkey = author
        self.createdAt = Date(timeIntervalSince1970: seconds)
        self.parentEventId = parent
        var tags: [[String]] = []
        if let root { tags.append(["e", root, "", "root"]) }
        if let parent, parent != root { tags.append(["e", parent, "", "reply"]) }
        self.tags = tags
    }
}

final class FeedThreadGroupingTests: XCTestCase {

    private func ids(_ thread: FeedThread<TestNote>) -> [String] {
        thread.entries.map(\.id)
    }

    private func depths(_ thread: FeedThread<TestNote>) -> [Int] {
        thread.entries.map(\.depth)
    }

    /// Popular: ranked roots come first, their replies are appended after
    /// them. A fresh reply on a low-ranked post must not lift it above the
    /// top-ranked one.
    func testKeepFeedOrderKeepsTheRankingDespiteNewerReplies() {
        let notes = [
            TestNote("top", at: 100),
            TestNote("second", at: 200),
            TestNote("reply", at: 900, parent: "second", root: "second", author: "bob"),
        ]

        let ranked = FeedThreadGrouping.build(notes: notes, keepFeedOrder: true)
        XCTAssertEqual(ranked.map(\.rootId), ["top", "second"])
        XCTAssertEqual(ranked[1].replies.map(\.id), ["reply"])

        // Without it, the reply's activity reorders them.
        XCTAssertEqual(FeedThreadGrouping.build(notes: notes).map(\.rootId), ["second", "top"])
    }

    /// Following, threaded, Replies switched off (Logen 12-10). Shown with
    /// replies on, "old" froze at its reply's time. Switching replies off
    /// drops the reply from the feed, but the frozen key used to keep "old"
    /// above the newer post. With replies off the feed is plain chronological
    /// by each post's own time; the parent is still shown, in its place.
    func testRepliesOffIsChronologicalByPostTimeNotByReplyTime() {
        let old = TestNote("old", at: 100)
        let newer = TestNote("newer", at: 500)
        let reply = TestNote("reply", at: 900, parent: "old", root: "old", author: "bob")

        // Replies on: activity order, and the keys freeze there.
        let on = FeedThreadGrouping.build(notes: [reply, newer, old],
            keepFeedOrder: FeedThreadGrouping.keepsFeedOrder(fetchesReplies: false, showReplies: true))
        let shownOn = FeedThreadGrouping.placeThreads(on, frozenKeys: [:], keepsFeedOrder: false, isLoading: false)
        XCTAssertEqual(shownOn.threads.map(\.rootId), ["old", "newer"], "replies on: a reply still lifts its parent")

        // Replies off: the feed as filtered (newest first, no replies).
        let keep = FeedThreadGrouping.keepsFeedOrder(fetchesReplies: false, showReplies: false)
        XCTAssertTrue(keep)
        let off = FeedThreadGrouping.build(notes: [newer, old], keepFeedOrder: keep)
        let shownOff = FeedThreadGrouping.placeThreads(off, frozenKeys: shownOn.keys, keepsFeedOrder: keep, isLoading: false)
        XCTAssertEqual(shownOff.threads.map(\.rootId), ["newer", "old"])
        XCTAssertTrue(shownOff.keys.isEmpty, "stale reply-time keys must not survive")

        // The old path: frozen keys put the parent back on top.
        XCTAssertEqual(FeedThreadGrouping.applyFrozenOrder(off, frozenKeys: shownOn.keys).threads.map(\.rootId),
                       ["old", "newer"])
    }

    /// With replies off, anything else grouped under an older post (a
    /// follow's repost names it as its parent) must not lift it either: the
    /// thread sits where the feed put its first note.
    func testRepliesOffKeepsFeedOrderForAnythingGroupedUnderAPost() {
        let repost = TestNote("repost", at: 800, parent: "old")
        let notes = [repost, TestNote("newer", at: 500), TestNote("old", at: 100)]
        let keep = FeedThreadGrouping.keepsFeedOrder(fetchesReplies: false, showReplies: false)
        XCTAssertEqual(FeedThreadGrouping.build(notes: notes, keepFeedOrder: keep).map(\.rootId), ["old", "newer"])
        XCTAssertEqual(FeedThreadGrouping.build(notes: [TestNote("newer", at: 500), TestNote("old", at: 100)],
                                                keepFeedOrder: keep).map(\.rootId), ["newer", "old"])
    }

    func testFeedOrderRule() {
        XCTAssertFalse(FeedThreadGrouping.keepsFeedOrder(fetchesReplies: false, showReplies: true))
        XCTAssertTrue(FeedThreadGrouping.keepsFeedOrder(fetchesReplies: false, showReplies: false))
        XCTAssertTrue(FeedThreadGrouping.keepsFeedOrder(fetchesReplies: true, showReplies: true))
    }

    /// Replies on, not loading: the frozen order is untouched.
    func testRepliesOnStillFreezesTheActivityOrder() {
        let threads = FeedThreadGrouping.build(notes: [TestNote("b", at: 200), TestNote("a", at: 100)])
        let frozen = ["a": Date(timeIntervalSince1970: 999), "b": Date(timeIntervalSince1970: 200)]
        let shown = FeedThreadGrouping.placeThreads(threads, frozenKeys: frozen, keepsFeedOrder: false, isLoading: false)
        XCTAssertEqual(shown.threads.map(\.rootId), ["a", "b"])
        XCTAssertEqual(shown.keys, frozen)
    }

    func testStandaloneNotesEachBecomeTheirOwnThread() {
        let notes = [TestNote("b", at: 200), TestNote("a", at: 100)]
        let threads = FeedThreadGrouping.build(notes: notes)

        XCTAssertEqual(threads.map(\.rootId), ["b", "a"])
        XCTAssertEqual(threads.map { $0.entries.count }, [1, 1])
        XCTAssertTrue(threads.allSatisfy { $0.replies.isEmpty })
    }

    func testRepliesCollapseIntoTheRootThreadInReadingOrder() {
        // root -> r1 -> r2, plus a second top-level reply r3.
        let notes = [
            TestNote("r3", at: 400, parent: "root", root: "root", author: "carol"),
            TestNote("r2", at: 300, parent: "r1", root: "root", author: "bob"),
            TestNote("r1", at: 200, parent: "root", root: "root", author: "bob"),
            TestNote("root", at: 100),
        ]

        let threads = FeedThreadGrouping.build(notes: notes)

        XCTAssertEqual(threads.count, 1)
        let thread = threads[0]
        XCTAssertEqual(thread.rootId, "root")
        XCTAssertEqual(thread.root?.id, "root")
        XCTAssertEqual(ids(thread), ["root", "r1", "r2", "r3"])
        XCTAssertEqual(depths(thread), [0, 1, 2, 1])
        XCTAssertEqual(thread.replies.map(\.id), ["r1", "r2", "r3"])
    }

    func testThreadsSortByLatestActivityNotRootAge() {
        // An old root with a fresh reply must outrank a newer standalone note.
        let notes = [
            TestNote("fresh", at: 500),
            TestNote("reply", at: 900, parent: "old", root: "old", author: "bob"),
            TestNote("old", at: 100),
        ]

        let threads = FeedThreadGrouping.build(notes: notes)

        XCTAssertEqual(threads.map(\.rootId), ["old", "fresh"])
        XCTAssertEqual(threads[0].latestActivity, Date(timeIntervalSince1970: 900))
    }

    /// Replying from Threaded View: the card you answered keeps its place
    /// until a re-sort (pull, pill, tab, return to the app).
    func testFrozenOrderKeepsARepliedThreadInPlace() {
        let before = FeedThreadGrouping.build(notes: [
            TestNote("a", at: 300), TestNote("b", at: 200), TestNote("c", at: 100),
        ])
        let frozen = FeedThreadGrouping.applyFrozenOrder(before, frozenKeys: [:])
        XCTAssertEqual(frozen.threads.map(\.rootId), ["a", "b", "c"])

        let after = FeedThreadGrouping.build(notes: [
            TestNote("mine", at: 900, parent: "c", root: "c", author: "me"),
            TestNote("a", at: 300), TestNote("b", at: 200), TestNote("c", at: 100),
        ])
        XCTAssertEqual(after.map(\.rootId), ["c", "a", "b"], "the plain sort lifts it")

        let held = FeedThreadGrouping.applyFrozenOrder(after, frozenKeys: frozen.keys)
        XCTAssertEqual(held.threads.map(\.rootId), ["a", "b", "c"])
        XCTAssertEqual(held.threads[2].entries.map(\.id), ["c", "mine"], "the reply shows in the card")

        let resorted = FeedThreadGrouping.applyFrozenOrder(after, frozenKeys: [:])
        XCTAssertEqual(resorted.threads.map(\.rootId), ["c", "a", "b"])
    }

    /// Unseen threads place by their own activity: a newly active one above,
    /// an older page below. Keys drop threads no longer shown.
    func testFrozenOrderPlacesNewThreadsByActivity() {
        let first = FeedThreadGrouping.applyFrozenOrder(
            FeedThreadGrouping.build(notes: [TestNote("a", at: 300), TestNote("b", at: 200)]),
            frozenKeys: [:])
        let next = FeedThreadGrouping.build(notes: [
            TestNote("new", at: 800),
            TestNote("late", at: 700, parent: "b", root: "b", author: "bob"),
            TestNote("a", at: 300), TestNote("b", at: 200), TestNote("old", at: 50),
        ])
        let held = FeedThreadGrouping.applyFrozenOrder(next, frozenKeys: first.keys.merging(["gone": Date()]) { a, _ in a })
        XCTAssertEqual(held.threads.map(\.rootId), ["new", "a", "b", "old"])
        XCTAssertEqual(Set(held.keys.keys), ["new", "a", "b", "old"])
    }

    func testMissingRootIsResolvedThroughTheCallback() {
        let missingRoot = TestNote("root", at: 100)
        let notes = [TestNote("r1", at: 200, parent: "root", root: "root", author: "bob")]

        let threads = FeedThreadGrouping.build(notes: notes) { id in
            id == "root" ? missingRoot : nil
        }

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].root?.id, "root")
        XCTAssertEqual(ids(threads[0]), ["root", "r1"])
        XCTAssertEqual(depths(threads[0]), [0, 1])
    }

    func testUnresolvableRootStillGroupsItsRepliesTogether() {
        // Two sibling replies whose shared root never loaded belong to one card,
        // not two — that is what the NIP-10 root tag is for.
        let notes = [
            TestNote("r2", at: 300, parent: "r1", root: "ghost", author: "bob"),
            TestNote("r1", at: 200, parent: "ghost", root: "ghost", author: "bob"),
        ]

        let threads = FeedThreadGrouping.build(notes: notes)

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].rootId, "ghost")
        XCTAssertNil(threads[0].root)
        XCTAssertEqual(ids(threads[0]), ["r1", "r2"])
        // Without a root to sit at depth 0, its replies start the indentation.
        XCTAssertEqual(depths(threads[0]), [1, 2])
        XCTAssertEqual(threads[0].replies.map(\.id), ["r1", "r2"])
    }

    func testIndentationStopsAtMaxDepth() {
        var notes = [TestNote("n0", at: 0)]
        for i in 1...(FeedThreadGrouping.maxDepth + 3) {
            notes.append(TestNote("n\(i)", at: TimeInterval(i), parent: "n\(i - 1)", root: "n0"))
        }

        let threads = FeedThreadGrouping.build(notes: notes.reversed())

        XCTAssertEqual(threads.count, 1)
        let observed = depths(threads[0])
        XCTAssertEqual(observed.first, 0)
        XCTAssertEqual(observed.max(), FeedThreadGrouping.maxDepth)
        // Every note is still present — capping indents, it never drops replies.
        XCTAssertEqual(observed.count, notes.count)
    }

    func testParticipantsAreRootFirstAndDeduplicated() {
        let notes = [
            TestNote("r2", at: 300, parent: "root", root: "root", author: "alice"),
            TestNote("r1", at: 200, parent: "root", root: "root", author: "bob"),
            TestNote("root", at: 100, author: "alice"),
        ]

        let threads = FeedThreadGrouping.build(notes: notes)

        XCTAssertEqual(threads[0].participantPubkeys, ["alice", "bob"])
    }

    func testCycleDoesNotHang() {
        // A malformed pair that each claim the other as parent must terminate.
        let notes = [
            TestNote("a", at: 100, parent: "b"),
            TestNote("b", at: 200, parent: "a"),
        ]

        let threads = FeedThreadGrouping.build(notes: notes)

        XCTAssertFalse(threads.isEmpty)
        let total = threads.reduce(0) { $0 + $1.entries.count }
        XCTAssertEqual(total, 2)
    }

    func testLatestRepliesKeepsTheNewestInReadingOrder() {
        // Reading order is r0, r1, r1a, r2, r2a, r3; the three newest are r2a,
        // r1a, r3. r1a and r2a answer r1 and r2, so those stay too; r0 folds.
        let notes = [
            TestNote("r2a", at: 600, parent: "r2", root: "root"),
            TestNote("r1a", at: 500, parent: "r1", root: "root"),
            TestNote("r3", at: 400, parent: "root", root: "root"),
            TestNote("r2", at: 300, parent: "root", root: "root"),
            TestNote("r1", at: 200, parent: "root", root: "root"),
            TestNote("r0", at: 150, parent: "root", root: "root"),
            TestNote("root", at: 100),
        ]
        let thread = FeedThreadGrouping.build(notes: notes)[0]

        XCTAssertEqual(thread.replies.map(\.id), ["r0", "r1", "r1a", "r2", "r2a", "r3"])
        XCTAssertEqual(thread.latestReplies(limit: 3).map(\.id), ["r1", "r1a", "r2", "r2a", "r3"])
        XCTAssertEqual(thread.latestReplies(limit: 6).map(\.id), thread.replies.map(\.id))
    }

    /// Logen 12-14: Kamo's "Does @jack no longer use NOSTR?". DarthCoin's
    /// "so jack is a cat?" answers Kamo's "#catstr", which answers DarthCoin's
    /// "Why do you care?". Folded to three, the cat reply showed last at root
    /// depth with its parents hidden; it must show under them.
    func testFoldedReplyKeepsItsParentChain() {
        let notes = [
            TestNote("logen", at: 3561, parent: "illost", root: "kamo"),
            TestNote("illost", at: 3186, parent: "kamo", root: "kamo"),
            TestNote("cat", at: 3150, parent: "catstr", root: "kamo"),
            TestNote("catstr", at: 3120, parent: "why", root: "kamo"),
            TestNote("why", at: 3034, parent: "kamo", root: "kamo"),
            TestNote("benking", at: 2662, parent: "kamo", root: "kamo"),
            TestNote("kamo", at: 2000),
        ]
        let thread = FeedThreadGrouping.build(notes: notes)[0]

        XCTAssertEqual(thread.replies.map(\.id), ["benking", "why", "catstr", "cat", "illost", "logen"])
        let shown = thread.latestReplies(limit: 3)
        XCTAssertEqual(shown.map(\.id), ["why", "catstr", "cat", "illost", "logen"])
        XCTAssertEqual(shown.map(\.depth), [1, 2, 3, 1, 2])
        XCTAssertEqual(thread.missingParentIds, [])
    }

    /// The same thread when "#catstr" never loaded: the cat reply sits under
    /// the root in time order, before the later il_lost_ branch, not after
    /// it; and its parent is named for the card to fetch.
    func testReplyWithAMissingParentSitsInTimeOrderUnderTheRoot() {
        let notes = [
            TestNote("logen", at: 3561, parent: "illost", root: "kamo"),
            TestNote("illost", at: 3186, parent: "kamo", root: "kamo"),
            TestNote("cat", at: 3150, parent: "catstr", root: "kamo"),
            TestNote("benking", at: 2662, parent: "kamo", root: "kamo"),
            TestNote("kamo", at: 2000),
        ]
        let thread = FeedThreadGrouping.build(notes: notes)[0]

        XCTAssertEqual(thread.replies.map(\.id), ["benking", "cat", "illost", "logen"])
        XCTAssertEqual(thread.replies.map(\.depth), [1, 1, 1, 2])
        XCTAssertEqual(thread.missingParentIds, ["catstr"])

        // Once fetched, the grouping puts it back under its parent.
        let catstr = TestNote("catstr", at: 3120, parent: "kamo", root: "kamo")
        let healed = FeedThreadGrouping.build(notes: notes) { $0 == "catstr" ? catstr : nil }[0]
        XCTAssertEqual(healed.replies.map(\.id), ["benking", "catstr", "cat", "illost", "logen"])
        XCTAssertEqual(healed.missingParentIds, [])
    }

    func testEmptyFeedProducesNoThreads() {
        XCTAssertTrue(FeedThreadGrouping.build(notes: [TestNote]()).isEmpty)
    }

    func testFetchedRootShowsWhenTheReplysParentIsMissing() {
        // r answers p, which no relay returned; r's NIP-10 root tag names
        // "root", which was fetched. The root is no ancestor of anything in
        // the pool, so the parent walk alone never added it and the card said
        // "Loading the start of this thread…" with the root already cached.
        let root = TestNote("root", at: 100, author: "dave")
        let notes = [TestNote("r", at: 300, parent: "p", root: "root", author: "bob")]

        let threads = FeedThreadGrouping.build(notes: notes) { $0 == "root" ? root : nil }

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].rootId, "root")
        XCTAssertEqual(threads[0].root?.id, "root")
        XCTAssertEqual(ids(threads[0]), ["root", "r"])
        XCTAssertEqual(depths(threads[0]), [0, 1])
    }

    // MARK: - replyTree (the thread view's condensed replies)

    func testReplyTreeIsDepthFirstOldestFirst() {
        let pool = [
            TestNote("b", at: 20, parent: "focus"),
            TestNote("a", at: 10, parent: "focus"),
            TestNote("a2", at: 40, parent: "a"),
            TestNote("a1", at: 30, parent: "a"),
            TestNote("other", at: 5, parent: "elsewhere"),
        ]
        let tree = FeedThreadGrouping.replyTree(under: "focus", in: pool)
        XCTAssertEqual(tree.map(\.note.id), ["a", "a1", "a2", "b"])
        XCTAssertEqual(tree.map(\.depth), [1, 2, 2, 1])
    }

    func testReplyTreeCapsDepthAndSurvivesCycles() {
        var pool = [TestNote("r1", at: 1, parent: "focus")]
        for i in 2...7 { pool.append(TestNote("r\(i)", at: Double(i), parent: "r\(i - 1)")) }
        pool.append(TestNote("focus", at: 0, parent: "r7"))  // a cycle back to the top
        let tree = FeedThreadGrouping.replyTree(under: "focus", in: pool)
        XCTAssertEqual(tree.count, 7)
        XCTAssertEqual(tree.map(\.depth).max(), FeedThreadGrouping.maxDepth)
    }
}
