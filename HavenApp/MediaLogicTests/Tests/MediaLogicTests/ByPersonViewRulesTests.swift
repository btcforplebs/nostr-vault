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

    func testSeenOnlyWhileOnScreen() {
        XCTAssertTrue(ByPersonSeenGate.marksSeen(personOpen: true, onScreen: true))
        XCTAssertFalse(ByPersonSeenGate.marksSeen(personOpen: true, onScreen: false))
        XCTAssertFalse(ByPersonSeenGate.marksSeen(personOpen: false, onScreen: true))
    }
}
