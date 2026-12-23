import XCTest
@testable import MediaLogic

private struct Note: ThreadGroupable {
    let id: String
    let parentEventId: String?
    let createdAt: Date
    let authorPubkey = "alice"
    let tags: [[String]] = []

    init(_ id: String, _ parent: String?, at time: Double) {
        self.id = id
        parentEventId = parent
        createdAt = Date(timeIntervalSince1970: time)
    }
}

/// A folded card shows the newest replies, and the open post whatever its age.
final class FoldedThreadKeepsOpenPostTests: XCTestCase {
    private let replies = (1...5).map { Note("r\($0)", "p", at: Double(10 + $0)) }

    private func ids(_ thread: FeedThread<Note>, keeping: Set<String> = []) -> [String] {
        thread.latestReplies(limit: 3, keeping: keeping).map(\.id)
    }

    /// The case that lost it: "Show" is remembered by root, and a parent that
    /// arrives names another one, so the card folds.
    func testKeptAfterTheRootChanges() {
        let parent = Note("p", "g", at: 5)
        let thread = FeedThreadGrouping.build(notes: replies) { $0 == "p" ? parent : nil }[0]
        XCTAssertEqual(thread.rootId, "g")
        XCTAssertEqual(ids(thread), ["p", "r3", "r4", "r5"])
        XCTAssertEqual(ids(thread, keeping: ["r1"]), ["p", "r1", "r3", "r4", "r5"])
    }

    func testKeptWhenAFourthReplyComesIn() {
        let thread = FeedThreadGrouping.build(notes: Array(replies.prefix(4)))[0]
        XCTAssertEqual(ids(thread), ["r2", "r3", "r4"])
        XCTAssertEqual(ids(thread, keeping: ["r1"]), ["r1", "r2", "r3", "r4"])
    }

    /// It keeps the reply it answers, so it doesn't read as an answer to the root.
    func testKeptWithTheReplyItAnswers() {
        let old = [Note("a", "p", at: 1), Note("a1", "a", at: 2)]
        let thread = FeedThreadGrouping.build(notes: old + replies)[0]
        XCTAssertEqual(ids(thread, keeping: ["a1"]), ["a", "a1", "r3", "r4", "r5"])
    }

    /// One the fold shows anyway, or one of another thread, adds nothing.
    func testKeepingChangesNothingElse() {
        let thread = FeedThreadGrouping.build(notes: replies)[0]
        XCTAssertEqual(ids(thread, keeping: ["r4", "elsewhere"]), ids(thread))
    }
}
