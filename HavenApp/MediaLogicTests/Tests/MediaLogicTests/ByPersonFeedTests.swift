import XCTest
@testable import MediaLogic

/// The By person feed: follows only, newest activity first, new counts since
/// last opened, reposts left out, last-seen per account.
final class ByPersonFeedTests: XCTestCase {
    private let me = String(repeating: "0", count: 64)
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)
    private let stranger = String(repeating: "c", count: 64)

    private func note(_ id: String, _ author: String, _ at: TimeInterval, _ text: String = "hi",
                      repostedBy: String? = nil) -> FeedNote {
        FeedNote(id: id, pubkey: author, content: text, createdAt: Date(timeIntervalSince1970: at),
                 tags: [], kind: 1, repostedBy: repostedBy)
    }

    private var follows: Set<String> { [alice, bob, me] }

    func testOnlyFollowsNotMeNotStrangers() {
        let rows = ByPersonFeed.rows(notes: [note("1", alice, 10), note("2", stranger, 20), note("3", me, 30)],
                                     follows: follows, me: me, lastSeen: [:])
        XCTAssertEqual(rows.map(\.pubkey), [alice])
    }

    func testNewestActivityFirst() {
        let rows = ByPersonFeed.rows(notes: [note("1", alice, 10), note("2", bob, 50), note("3", alice, 40)],
                                     follows: follows, me: me, lastSeen: [:])
        XCTAssertEqual(rows.map(\.pubkey), [bob, alice])
        XCTAssertEqual(rows[1].latest.id, "3")
        XCTAssertEqual(rows[1].totalCount, 2)
    }

    func testNeverOpenedMeansAllNew() {
        let rows = ByPersonFeed.rows(notes: [note("1", alice, 10), note("2", alice, 20)],
                                     follows: follows, me: me, lastSeen: [:])
        XCTAssertEqual(rows.first?.newCount, 2)
    }

    func testNewCountsOnlyAfterLastSeen() {
        let rows = ByPersonFeed.rows(notes: [note("1", alice, 10), note("2", alice, 20), note("3", alice, 30)],
                                     follows: follows, me: me, lastSeen: [alice: 20])
        XCTAssertEqual(rows.first?.newCount, 1)
    }

    func testRepostsAreLeftOut() {
        // A repost's pubkey is the original author; the follower only reposted.
        let rows = ByPersonFeed.rows(notes: [note("1", stranger, 10, repostedBy: alice),
                                             note("2", alice, 5, repostedBy: bob)],
                                     follows: follows, me: me, lastSeen: [:])
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(ByPersonFeed.notes(of: alice, in: [note("2", alice, 5, repostedBy: bob)]).isEmpty)
    }

    func testOpeningMarksNewestNoteNotClock() {
        let notes = [note("1", alice, 10), note("2", alice, 30), note("3", bob, 99)]
        let seen = ByPersonFeed.markedSeen(alice, notes: notes, lastSeen: [:])
        XCTAssertEqual(seen[alice], 30)
        XCTAssertNil(seen[bob])
        XCTAssertEqual(ByPersonFeed.rows(notes: notes, follows: follows, me: me, lastSeen: seen)
            .first { $0.pubkey == alice }?.newCount, 0)
        // A late-arriving note written after 30 still counts as new.
        let later = notes + [note("4", alice, 31)]
        XCTAssertEqual(ByPersonFeed.rows(notes: later, follows: follows, me: me, lastSeen: seen)
            .first { $0.pubkey == alice }?.newCount, 1)
    }

    func testMarkingSeenNeverGoesBack() {
        let seen = ByPersonFeed.markedSeen(alice, notes: [note("1", alice, 10)], lastSeen: [alice: 50])
        XCTAssertEqual(seen[alice], 50)
    }

    func testPersonNotesNewestFirst() {
        let notes = ByPersonFeed.notes(of: alice, in: [note("1", alice, 10), note("2", bob, 20), note("3", alice, 30)])
        XCTAssertEqual(notes.map(\.id), ["3", "1"])
    }

    func testPreviewFoldsWhitespace() {
        XCTAssertEqual(ByPersonFeed.preview(note("1", alice, 1, "  gm\n\nfrens  ")), "gm frens")
        XCTAssertEqual(ByPersonFeed.preview(note("2", alice, 1, "")), "Note")
    }

    func testSeenIsStoredPerAccount() {
        let defaults = UserDefaults(suiteName: "ByPersonFeedTests")!
        defaults.removePersistentDomain(forName: "ByPersonFeedTests")
        let store = ByPersonSeenStore(defaults: defaults)
        store.save([alice: 42], account: me)
        XCTAssertEqual(store.load(account: me), [alice: 42])
        XCTAssertEqual(store.load(account: bob), [:])
        store.save([alice: 1], account: "")
        XCTAssertEqual(store.load(account: ""), [:])
    }
}
