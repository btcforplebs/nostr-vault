import XCTest
@testable import MediaLogic

/// A repost of a reply shows the reply icon and "reply to X", the way web
/// does. Display only: `isReply` stays false, so the Replies filter still
/// treats it as a repost.
final class RepostReplyMarkerTests: XCTestCase {
    private let reposter = String(repeating: "a", count: 64)
    private let author = String(repeating: "b", count: 64)
    private let parentAuthor = String(repeating: "d", count: 64)
    private let originalId = String(repeating: "c", count: 64)
    private let parentId = String(repeating: "e", count: 64)

    private var replyTags: [[String]] {
        [["e", parentId, "", "reply", parentAuthor], ["p", parentAuthor]]
    }

    private func embedded(tags: [[String]]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [
            "id": originalId, "kind": 1, "pubkey": author, "created_at": 1700000000,
            "tags": tags, "content": "inner text", "sig": "00",
        ])
        return String(data: data, encoding: .utf8)!
    }

    private func repost(content: String) -> FeedNote {
        FeedNote(id: "r", pubkey: reposter, content: content, createdAt: Date(),
                 tags: [["e", originalId], ["p", author]], kind: 6, repostedBy: reposter, verify: { _ in true })
    }

    func testEmbeddedReplyRepostShowsMarkerButIsNotAReply() {
        let note = repost(content: embedded(tags: replyTags))
        XCTAssertTrue(note.showsReplyMarker)
        XCTAssertEqual(note.shownReplyToPubkey, parentAuthor)
        XCTAssertFalse(note.isReply, "filters still count it as a repost")
        XCTAssertNil(note.replyToPubkey)
        XCTAssertNil(note.parentEventId, "no parent drawn above a repost")
    }

    func testEmbeddedRepostOfPlainNoteShowsNoMarker() {
        let note = repost(content: embedded(tags: []))
        XCTAssertFalse(note.showsReplyMarker)
        XCTAssertNil(note.shownReplyToPubkey)
    }

    func testEmbeddedMentionOnlyIsNotAReplyMarker() {
        let note = repost(content: embedded(tags: [["e", parentId, "", "mention"]]))
        XCTAssertFalse(note.showsReplyMarker)
    }

    func testBareRepostAsksTheFetchedOriginal() {
        let bare = repost(content: "")
        XCTAssertFalse(bare.showsReplyMarker, "its own e/p target is not a reply")
        XCTAssertFalse(FeedNote.replyMarkerSource(for: bare, original: nil).showsReplyMarker)

        let original = FeedNote(id: originalId, pubkey: author, content: "inner text", createdAt: Date(),
                                tags: replyTags, kind: 1)
        let source = FeedNote.replyMarkerSource(for: bare, original: original)
        XCTAssertTrue(source.showsReplyMarker)
        XCTAssertEqual(source.shownReplyToPubkey, parentAuthor)

        let plain = FeedNote(id: originalId, pubkey: author, content: "x", createdAt: Date(), tags: [], kind: 1)
        XCTAssertFalse(FeedNote.replyMarkerSource(for: bare, original: plain).showsReplyMarker)
    }

    func testPlainReplyUnchanged() {
        let reply = FeedNote(id: "p", pubkey: author, content: "hi", createdAt: Date(), tags: replyTags, kind: 1)
        XCTAssertTrue(reply.showsReplyMarker)
        XCTAssertEqual(reply.shownReplyToPubkey, reply.replyToPubkey)
        let embeddedNote = repost(content: embedded(tags: replyTags))
        XCTAssertTrue(FeedNote.replyMarkerSource(for: embeddedNote, original: reply) == embeddedNote,
                      "an embedded repost keeps its own marker")
    }

    func testRepliesOffStillKeepsAReplyRepost() {
        let note = repost(content: embedded(tags: replyTags))
        let kept = FeedFilterEngine.filterFeedNotes(
            notes: [note], mode: .global, gate: WebGate.Web(own: [reposter], web: [reposter, author]),
            showReposts: true, showReplies: false,
            followedPubkeys: [], popularFilter: .all, popularNoteScores: [:]
        )
        XCTAssertEqual(kept.map(\.id), ["r"])
    }
}
