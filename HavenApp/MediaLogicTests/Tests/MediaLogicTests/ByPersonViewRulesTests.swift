import XCTest
@testable import MediaLogic

/// By person on screen: rows memoized, scroll on open/Back, seen only while shown.
final class ByPersonViewRulesTests: XCTestCase {
    private let me = String(repeating: "0", count: 64)
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)

    private func note(_ id: String, _ author: String, _ at: TimeInterval) -> FeedNote {
        FeedNote(id: id, pubkey: author, content: "hi", createdAt: Date(timeIntervalSince1970: at),
                 tags: [], kind: 1, repostedBy: nil)
    }

    func testRowsReusedWhileInputsUnchanged() {
        let memo = ByPersonRowsMemo()
        let notes = [note("1", alice, 10), note("2", bob, 20)]
        let first = memo.rows(notes: notes, follows: [alice, bob], me: me, lastSeen: [:])
        let again = memo.rows(notes: notes, follows: [alice, bob], me: me, lastSeen: [:])
        XCTAssertEqual(first, again)
        XCTAssertEqual(memo.builds, 1)
    }

    func testRowsRebuiltWhenNotesSeenOrFollowsChange() {
        let memo = ByPersonRowsMemo()
        var notes = [note("1", alice, 10)]
        _ = memo.rows(notes: notes, follows: [alice, bob], me: me, lastSeen: [:])
        notes.append(note("2", bob, 20))
        XCTAssertEqual(memo.rows(notes: notes, follows: [alice, bob], me: me, lastSeen: [:]).map(\.pubkey), [bob, alice])
        let seen = memo.rows(notes: notes, follows: [alice, bob], me: me, lastSeen: [bob: 20])
        XCTAssertEqual(seen.first?.newCount, 0)
        XCTAssertEqual(memo.rows(notes: notes, follows: [alice], me: me, lastSeen: [bob: 20]).map(\.pubkey), [alice])
        XCTAssertEqual(memo.rows(notes: notes, follows: [alice], me: bob, lastSeen: [bob: 20]).map(\.pubkey), [alice])
        XCTAssertEqual(memo.builds, 5)
    }

    func testOpeningScrollsToTopBackReturnsToRow() {
        XCTAssertEqual(ByPersonScroll.target(from: nil, to: alice), .top)
        XCTAssertEqual(ByPersonScroll.target(from: alice, to: bob), .top)
        XCTAssertEqual(ByPersonScroll.target(from: alice, to: nil), .row(alice))
        XCTAssertEqual(ByPersonScroll.anchorId(for: alice), "byPerson.row." + alice)
    }

    func testBackPutsTheRowWhereItWas() {
        XCTAssertEqual(ByPersonScroll.target(from: alice, to: nil, anchorY: 0.2), .row(alice, anchorY: 0.2))
        XCTAssertEqual(ByPersonScroll.target(from: alice, to: bob, anchorY: 0.2), .top)
        // Row 68 tall in an 800 view: top at 366 is anchor 0.5, i.e. scrollTo lands its top at 0.5 * 732.
        XCTAssertEqual(ByPersonScroll.anchorY(rowTop: 366, rowHeight: 68, viewport: 800), 0.5, accuracy: 0.0001)
        XCTAssertEqual(ByPersonScroll.anchorY(rowTop: 0, rowHeight: 68, viewport: 800), 0)
        // Partly off screen: clamped to the nearest edge.
        XCTAssertEqual(ByPersonScroll.anchorY(rowTop: -30, rowHeight: 68, viewport: 800), 0)
        XCTAssertEqual(ByPersonScroll.anchorY(rowTop: 790, rowHeight: 68, viewport: 800), 1)
        XCTAssertEqual(ByPersonScroll.anchorY(rowTop: 10, rowHeight: 900, viewport: 800), 0.5)
    }

    func testSwipeBackGoesPastAThirdOrOnAFlick() {
        XCTAssertTrue(ByPersonSwipeRule.goesBack(dx: 140, velocity: 0, width: 390))
        XCTAssertFalse(ByPersonSwipeRule.goesBack(dx: 120, velocity: 0, width: 390))
        XCTAssertTrue(ByPersonSwipeRule.goesBack(dx: 40, velocity: 900, width: 390))
        XCTAssertFalse(ByPersonSwipeRule.goesBack(dx: 10, velocity: 900, width: 390))
        XCTAssertFalse(ByPersonSwipeRule.goesBack(dx: 300, velocity: -400, width: 390))
        XCTAssertFalse(ByPersonSwipeRule.goesBack(dx: 0, velocity: 0, width: 0))
    }

    func testSeenOnlyWhileOnScreen() {
        XCTAssertTrue(ByPersonSeenGate.marksSeen(personOpen: true, onScreen: true))
        XCTAssertFalse(ByPersonSeenGate.marksSeen(personOpen: true, onScreen: false))
        XCTAssertFalse(ByPersonSeenGate.marksSeen(personOpen: false, onScreen: true))
    }

    // MARK: Threaded person view

    private func reply(_ id: String, _ author: String, _ at: TimeInterval, to parent: String) -> FeedNote {
        FeedNote(id: id, pubkey: author, content: "re", createdAt: Date(timeIntervalSince1970: at),
                 tags: [["e", parent, "", "reply"]], kind: 1, repostedBy: nil)
    }

    /// Following's threads, built exactly as the threaded timeline builds them.
    private func followingThreads(_ notes: [FeedNote]) -> [FeedThread<FeedNote>] {
        let index = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return FeedThreadGrouping.groupFeed(notes: notes, keepFeedOrder: false, blocked: []) { index[$0] }
    }

    func testPersonGetsFollowingsOwnThreadCards() {
        // Bob posts, Alice replies to him; Alice also posts alone; Bob posts alone.
        let notes = [note("b1", bob, 10), reply("a1", alice, 20, to: "b1"),
                     note("a2", alice, 30), note("b2", bob, 40)]
        let following = followingThreads(notes)
        let aliceIds = Set(ByPersonFeed.notes(of: alice, in: notes).map(\.id))
        let out = ByPersonThreads.threads(holding: aliceIds, in: following)
        // Her reply comes inside Bob's conversation, not as a loose row, and
        // the cards keep Following's order and shape.
        XCTAssertEqual(out.map(\.rootId), following.map(\.rootId).filter { ["b1", "a2"].contains($0) })
        let bobThread = out.first { $0.rootId == "b1" }
        XCTAssertEqual(bobThread?.entries.map(\.note.id), ["b1", "a1"])
        XCTAssertEqual(bobThread?.entries.map(\.depth), [0, 1])
    }

    func testPersonsRepostBringsItsCard() {
        // A repost is the reposter's activity (#3977), so Following's card for it shows under them.
        let repost = FeedNote(id: "b1", pubkey: bob, content: "hi", createdAt: Date(timeIntervalSince1970: 50),
                              tags: [], kind: 6, repostedBy: alice)
        let notes = [repost, note("a2", alice, 30)]
        let aliceIds = Set(ByPersonFeed.notes(of: alice, in: notes).map(\.id))
        XCTAssertEqual(Set(ByPersonThreads.threads(holding: aliceIds, in: followingThreads(notes)).map(\.rootId)), ["b1", "a2"])
        XCTAssertTrue(ByPersonFeed.notes(of: bob, in: notes).isEmpty)
    }

    func testNoNotesNoThreads() {
        XCTAssertTrue(ByPersonThreads.threads(holding: [], in: followingThreads([note("b1", bob, 10)])).isEmpty)
    }
}
