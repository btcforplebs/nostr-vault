import XCTest
@testable import MediaLogic

/// The paths a muted post still reached the screen by (Logen 12-07,
/// "scruples"; RESEARCH/NV_MUTED_WORDS_CHECK_2026_12_07.md §3). The word
/// match itself was right; the post came back as a thread's context, as a
/// bare repost's original, and waited on the private part.
final class MutedWordsLeakTests: XCTestCase {
    private let me = String(repeating: "0", count: 64)
    private let follow = String(repeating: "1", count: 64)
    private let stranger = String(repeating: "4", count: 64)
    private let muted = MuteList(publicTags: [["word", "scruples"]])

    private struct Note: ThreadGroupable {
        let id: String
        let authorPubkey: String
        let createdAt: Date
        let parentEventId: String?
        let tags: [[String]]
        let content: String

        init(_ id: String, at seconds: TimeInterval, parent: String? = nil, root: String? = nil,
             author: String = "alice", _ content: String = "gm") {
            self.id = id
            self.authorPubkey = author
            self.createdAt = Date(timeIntervalSince1970: seconds)
            self.parentEventId = parent
            var tags: [[String]] = []
            if let top = root ?? parent { tags.append(["e", top, "", "root"]) }
            if let parent, parent != (root ?? parent) { tags.append(["e", parent, "", "reply"]) }
            self.tags = tags
            self.content = content
        }
    }

    private func hides(_ note: Note) -> Bool {
        muted.hides(id: note.id, content: note.content, tags: note.tags, parentId: note.parentEventId)
    }

    // MARK: - Thread context (A)

    /// A follow's reply to a muted post: the muted root lives only in the
    /// caches, and the builder pulled it back in as the card's root.
    func testMutedRootIsNotPulledInAsContext() {
        let caches = ["root": Note("root", at: 100, author: stranger, "Scruples is mooning")]
        let feed = [Note("reply", at: 200, parent: "root", author: follow, "lol"), Note("b", at: 150)]
        let unmuted = FeedThreadGrouping.groupFeed(notes: feed, keepFeedOrder: false, blocked: []) { caches[$0] }
        XCTAssertEqual(unmuted.first?.root?.id, "root", "positive control: without hides the root comes back")

        let threads = FeedThreadGrouping.groupFeed(notes: feed, keepFeedOrder: false, blocked: [],
                                                   hides: hides) { caches[$0] }
        XCTAssertFalse(threads.flatMap(\.entries).contains { $0.note.id == "root" })
        // Withheld like a blocked author's root: the conversation goes, it
        // doesn't sit on "Loading the start of this thread…".
        XCTAssertEqual(threads.map(\.rootId), ["b"])
    }

    /// A muted reply between a reply and an unmuted root isn't drawn either.
    func testMutedAncestorIsSkippedButRootStays() {
        let caches = ["root": Note("root", at: 100),
                      "mid": Note("mid", at: 150, parent: "root", author: stranger, "#scruples to the moon")]
        let feed = [Note("leaf", at: 200, parent: "mid", root: "root", author: follow)]
        let threads = FeedThreadGrouping.groupFeed(notes: feed, keepFeedOrder: false, blocked: [],
                                                   hides: hides) { caches[$0] }
        let ids = threads.flatMap(\.entries).map(\.note.id)
        XCTAssertFalse(ids.contains("mid"))
        XCTAssertTrue(ids.contains("leaf"))
    }

    /// Replies fetched for a thread (Global) skip the feed filter.
    func testMutedFetchedReplyIsDropped() {
        let feed = [Note("root", at: 100), Note("r", at: 200, parent: "root", author: stranger, "SCRUPLES")]
        let threads = FeedThreadGrouping.groupFeed(notes: feed, keepFeedOrder: false, blocked: [],
                                                   hides: hides) { _ in nil }
        XCTAssertEqual(threads.flatMap(\.entries).map(\.note.id), ["root"])
    }

    // MARK: - Bare reposts (C)

    private func filter(_ notes: [FeedNote], noteOf: @escaping (String) -> FeedNote?) -> [String] {
        FeedFilterEngine.filterFeedNotes(
            notes: notes, mode: .following,
            gate: WebGate.Web(own: [me], web: [follow, stranger], mutes: muted),
            showReposts: true, showReplies: true, followedPubkeys: [follow], ownPubkey: me,
            popularFilter: .all, popularNoteScores: [:],
            authorOf: { noteOf($0)?.pubkey }, noteOf: noteOf).map(\.id)
    }

    func testBareRepostOfMutedPostIsHiddenOnceTheOriginalLoads() {
        let original = FeedNote(id: "orig", pubkey: stranger, content: "buy scruples now", createdAt: Date(),
                                tags: [], kind: 1)
        let bare = FeedNote(id: "rp", pubkey: follow, content: "", createdAt: Date(),
                            tags: [["e", "orig"], ["p", stranger]], kind: 6)
        XCTAssertEqual(filter([bare], noteOf: { _ in nil }), ["rp"], "not loaded yet: nothing to judge")
        XCTAssertEqual(filter([bare], noteOf: { $0 == "orig" ? original : nil }), [])
        let fine = FeedNote(id: "orig", pubkey: stranger, content: "gm", createdAt: Date(), tags: [], kind: 1)
        XCTAssertEqual(filter([bare], noteOf: { $0 == "orig" ? fine : nil }), ["rp"])
    }

    func testBareRepostOfMutedHashtagIsHidden() {
        let list = MuteList(publicTags: [["t", "scruples"]])
        let original = FeedNote(id: "orig", pubkey: stranger, content: "gm", createdAt: Date(),
                                tags: [["t", "Scruples"]], kind: 1)
        let bare = FeedNote(id: "rp", pubkey: follow, content: "", createdAt: Date(), tags: [["e", "orig"]], kind: 6)
        let subject = WebGate.Subject.feed(bare, noteOf: { $0 == "orig" ? original : nil })
        XCTAssertTrue(WebGate.isBlocked(subject, in: WebGate.Web(own: [me], web: [follow], mutes: list)))
    }

    // MARK: - Public words first (E)

    func testPublicFirstAppliesNewPublicWordsAndKeepsPreviousPrivateOnes() {
        let previous = MuteList(publicTags: [["word", "old"]],
                                privateTags: [["word", "secret"], ["p", stranger], ["t", "hidden"]])
        let interim = MuteList.publicFirst(publicTags: [["word", "scruples"], ["p", follow]], previous: previous)
        XCTAssertTrue(interim.hides(id: "x", content: "Scruples!", tags: []))
        XCTAssertTrue(interim.hides(id: "x", content: "a secret", tags: []), "a private word must not lapse")
        XCTAssertTrue(interim.hides(id: "x", content: "gm", tags: [["t", "hidden"]]))
        XCTAssertEqual(interim.privatePubkeys, [stranger])
        XCTAssertEqual(interim.publicWords, ["scruples"])
        XCTAssertEqual(interim.privateWords, ["secret"])
        XCTAssertFalse(interim.hides(id: "x", content: "old news", tags: []), "a dropped public word goes at once")
    }

    func testPublicFirstFromNothingIsThePublicPart() {
        let interim = MuteList.publicFirst(publicTags: [["word", "scruples"]], previous: .empty)
        XCTAssertEqual(interim, MuteList(publicTags: [["word", "scruples"]]))
    }

    // MARK: - Refresh on return (D)

    func testForegroundRefreshIsThrottled() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(MuteList.foregroundRefreshIsDue(lastAsked: nil, now: t))
        XCTAssertFalse(MuteList.foregroundRefreshIsDue(lastAsked: t, now: t.addingTimeInterval(299)))
        XCTAssertTrue(MuteList.foregroundRefreshIsDue(lastAsked: t, now: t.addingTimeInterval(300)))
    }
}
