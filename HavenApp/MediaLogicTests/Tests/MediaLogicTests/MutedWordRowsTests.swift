import XCTest
@testable import MediaLogic

/// A note hidden only by a muted word stays in the feed as a "Hidden: muted
/// word" row; a muted person, thread or hashtag still hides it completely,
/// even when it also matches the word (Logen 12-13).
final class MutedWordRowsTests: XCTestCase {
    private let me = String(repeating: "0", count: 64)
    private let follow = String(repeating: "1", count: 64)
    private let mutedPerson = String(repeating: "2", count: 64)
    private let privatelyMuted = String(repeating: "3", count: 64)
    private let mutedThread = String(repeating: "a", count: 64)

    private var mutes: MuteList {
        MuteList(publicTags: [["word", "scruples"], ["e", mutedThread], ["t", "spoilers"]],
                 privateTags: [["p", privatelyMuted]])
    }

    private func gate() -> WebGate.Web {
        WebGate.Web(own: [me], web: [follow, mutedPerson, privatelyMuted], blocked: [mutedPerson], mutes: mutes)
    }

    private func note(_ id: String, by author: String, _ content: String, replyTo parent: String? = nil,
                      tags extra: [[String]] = []) -> FeedNote {
        var tags = extra
        if let parent { tags.append(["e", parent, "", "root"]) }
        return FeedNote(id: id, pubkey: author, content: content,
                        createdAt: Date(timeIntervalSince1970: 1_800_000_000), tags: tags, kind: 1)
    }

    private func run(_ notes: [FeedNote], keep: Bool = true) -> [String] {
        FeedFilterEngine.filterFeedNotes(notes: notes, mode: .following, gate: gate(), showReposts: true,
                                         showReplies: true, followedPubkeys: [follow, mutedPerson, privatelyMuted],
                                         ownPubkey: me, popularFilter: .all, popularNoteScores: [:],
                                         keepWordMutedRows: keep).map(\.id)
    }

    private var wordOnly: FeedNote { note("word", by: follow, "Scruples is mooning") }
    private var personAndWord: FeedNote { note("person", by: mutedPerson, "Scruples is mooning") }
    private var privatePersonAndWord: FeedNote { note("private", by: privatelyMuted, "scruples again") }
    private var threadAndWord: FeedNote { note("thread", by: follow, "scruples", replyTo: mutedThread) }
    private var hashtagAndWord: FeedNote { note("tag", by: follow, "scruples #spoilers", tags: [["t", "spoilers"]]) }
    private var clean: FeedNote { note("clean", by: follow, "gm") }

    func testWordOnlyNoteStaysAsARowAndIsNamed() {
        let all = [wordOnly, clean]
        XCTAssertEqual(run(all, keep: false), ["clean"], "positive control: without rows the word hides the note")
        let kept = run(all)
        XCTAssertEqual(kept, ["word", "clean"])
        let rows = FeedFilterEngine.filterFeedNotes(notes: all, mode: .following, gate: gate(), showReposts: true,
                                                    showReplies: true, followedPubkeys: [follow], ownPubkey: me,
                                                    popularFilter: .all, popularNoteScores: [:], keepWordMutedRows: true)
        XCTAssertEqual(MutedWordRows.wordMutedIds(rows, gate: gate()), ["word"])
    }

    func testMutedPersonStaysFullyHiddenEvenWithTheWord() {
        XCTAssertEqual(run([personAndWord, privatePersonAndWord, clean]), ["clean"])
        XCTAssertEqual(run([note("p2", by: mutedPerson, "gm")]), [], "a muted person without the word too")
    }

    func testMutedThreadAndHashtagStayFullyHidden() {
        XCTAssertEqual(run([threadAndWord, hashtagAndWord, clean]), ["clean"])
    }

    func testArticlesAndPollsKeepHidingTheWord() {
        let article = FeedNote(id: "art", pubkey: follow, content: "scruples", createdAt: Date(), tags: [["d", "x"]],
                               kind: 30023)
        let kept = FeedFilterEngine.filterFeedNotes(notes: [article], mode: .articles, gate: gate(), showReposts: true,
                                                    showReplies: true, followedPubkeys: [follow], ownPubkey: me,
                                                    popularFilter: .all, popularNoteScores: [:], keepWordMutedRows: true)
        XCTAssertEqual(kept, [])
    }

    func testThreadedKeepsWordOnlyPostsToFold() {
        let m = mutes
        XCTAssertFalse(MutedWordRows.groupingHides(wordOnly, mutes: m))
        XCTAssertTrue(MutedWordRows.hiddenByWordsOnly(wordOnly, mutes: m))
        let reply = note("r", by: follow, "scruples", replyTo: String(repeating: "b", count: 64))
        XCTAssertFalse(MutedWordRows.groupingHides(reply, mutes: m), "it folds into the thread's row")
        XCTAssertTrue(MutedWordRows.hiddenByWordsOnly(reply, mutes: m))
        XCTAssertTrue(MutedWordRows.groupingHides(threadAndWord, mutes: m))
        XCTAssertTrue(MutedWordRows.groupingHides(hashtagAndWord, mutes: m))
        XCTAssertFalse(MutedWordRows.hiddenByWordsOnly(hashtagAndWord, mutes: m))
        XCTAssertFalse(MutedWordRows.groupingHides(clean, mutes: m))
        XCTAssertFalse(MutedWordRows.hiddenByWordsOnly(clean, mutes: m))
    }
}
