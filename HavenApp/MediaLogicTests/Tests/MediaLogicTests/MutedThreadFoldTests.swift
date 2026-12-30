import XCTest
@testable import MediaLogic

/// One "Thread contains muted words" row per thread (Logen 2026-12-30), and
/// Show, which never brings a muted person back.
final class MutedThreadFoldTests: XCTestCase {
    private let me = String(repeating: "0", count: 64)
    private let follow = String(repeating: "1", count: 64)
    private let mutedPerson = String(repeating: "2", count: 64)
    private let privatelyMuted = String(repeating: "3", count: 64)

    private var mutes: MuteList { MuteList(publicTags: [["word", "scruples"]], privateTags: [["p", privatelyMuted]]) }
    private var gate: WebGate.Web {
        WebGate.Web(own: [me], web: [follow, mutedPerson, privatelyMuted], blocked: [mutedPerson], mutes: mutes)
    }

    private func note(_ id: String, _ content: String = "gm", at: TimeInterval = 100, under parent: String? = nil,
                      root: String = "root", by author: String? = nil) -> FeedNote {
        var tags: [[String]] = []
        if let parent {
            tags = parent == root ? [["e", root, "", "root"]] : [["e", root, "", "root"], ["e", parent, "", "reply"]]
        }
        return FeedNote(id: id, pubkey: author ?? follow, content: content, createdAt: Date(timeIntervalSince1970: at), tags: tags, kind: 1)
    }

    private func hidden(_ note: FeedNote) -> Bool { MutedWordRows.isWordOnly(note, gate: gate) }

    private func groups(_ notes: [FeedNote], frozenOrder: Bool = false) -> [FeedThread<FeedNote>] {
        let m = mutes
        let shown = FeedFilterEngine.filterFeedNotes(notes: notes, mode: .following, gate: gate, showReposts: true, showReplies: true,
                                                     followedPubkeys: [follow, mutedPerson, privatelyMuted], ownPubkey: me,
                                                     popularFilter: .all, popularNoteScores: [:], keepWordMutedRows: true)
        return FeedThreadGrouping.groupFeed(notes: shown, keepFeedOrder: frozenOrder, blocked: [mutedPerson, privatelyMuted],
                                            hides: { MutedWordRows.groupingHides($0, mutes: m) }, isWordMuted: hidden,
                                            find: { id in notes.first { $0.id == id } })
    }

    func testTheRowsWords() { XCTAssertEqual(MutedThreadFold.label, "Thread contains muted words") }

    // MARK: Threaded feed

    func testAFirstPostWithTheWordFoldsTheWholeThread() throws {
        let thread = try XCTUnwrap(groups([note("root", "scruples"), note("a", at: 200, under: "root"), note("b", at: 300, under: "a")]).first)
        XCTAssertTrue(thread.isAllFolded)
        XCTAssertEqual(thread.folded.thread.entries.map(\.id), ["root"], "one row, no answers")
        XCTAssertEqual(thread.folded.rowId, "root")
        XCTAssertEqual(thread.entries.map(\.id), ["root", "a", "b"], "Show has everything, each in its place")
    }

    func testHiddenRepliesAndTheirAnswersAreOneRowInTheFirstOnesPlace() throws {
        let thread = try XCTUnwrap(groups([
            note("root"), note("a", at: 200, under: "root"), note("a1", "Scruples", at: 210, under: "a"), note("a2", at: 220, under: "a1"),
            note("b", at: 300, under: "root"), note("c", "scruples", at: 400, under: "root"), note("d", at: 500, under: "root"),
        ]).first)
        XCTAssertFalse(thread.isAllFolded)
        XCTAssertEqual(thread.foldedIds, ["a1", "a2", "c"])
        XCTAssertEqual(thread.folded.thread.entries.map(\.id), ["root", "a", "a1", "b", "d"])
        XCTAssertEqual(thread.folded.rowId, "a1")
    }

    /// The whole thread is one row, though one reply answers a post that isn't in it.
    private func assertOneRow(_ notes: [FeedNote], shown: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        let threads = groups(notes)
        XCTAssertEqual(threads.map(\.rootId), ["root"], file: file, line: line)
        let thread = try XCTUnwrap(threads.first, file: file, line: line)
        XCTAssertTrue(thread.isAllFolded, "the card would draw the hidden first post", file: file, line: line)
        XCTAssertFalse(thread.isOneHiddenPost, file: file, line: line)
        XCTAssertEqual(thread.folded.thread.entries.map(\.id), ["root"], file: file, line: line)
        XCTAssertEqual(Set(thread.entries.map(\.id)), Set(shown), "what Show opens", file: file, line: line)
        XCTAssertFalse(thread.entries.contains { [mutedPerson, privatelyMuted].contains($0.note.pubkey) }, file: file, line: line)
    }

    func testAHiddenFirstPostFoldsAReplyWhoseParentNeverLoaded() throws {
        try assertOneRow([note("root", "scruples"), note("a", at: 200, under: "root"), note("c", at: 300, under: "missing")],
                         shown: ["root", "a", "c"])
    }

    func testAHiddenFirstPostFoldsAReplyToAMutedPerson() throws {
        for person in [mutedPerson, privatelyMuted] {
            try assertOneRow([note("root", "scruples"), note("p", at: 200, under: "root", by: person), note("c", at: 300, under: "p")],
                             shown: ["root", "c"])
        }
    }

    func testAHiddenPostAloneIsNoThread() throws {
        XCTAssertTrue(try XCTUnwrap(groups([note("one", "scruples")]).first).isOneHiddenPost)
        XCTAssertFalse(try XCTUnwrap(groups([note("one")]).first).isOneHiddenPost)
        XCTAssertFalse(try XCTUnwrap(groups([note("root", "scruples"), note("a", at: 200, under: "root")]).first).isOneHiddenPost)
    }

    func testAThreadWithNoWordIsUntouched() throws {
        let thread = try XCTUnwrap(groups([note("root"), note("a", at: 200, under: "root")]).first)
        XCTAssertNil(thread.folded.rowId)
        XCTAssertEqual(thread.folded.thread.entries.map(\.id), ["root", "a"])
        XCTAssertFalse(thread.isAllFolded)
    }

    func testAFoldedReplyDoesNotLiftItsThread() {
        let threads = groups([note("root"), note("a", "scruples", at: 900, under: "root"), note("newer", at: 500)])
        XCTAssertEqual(threads.map(\.rootId), ["newer", "root"])
        XCTAssertEqual(groups([note("root"), note("a", at: 900, under: "root"), note("newer", at: 500)]).map(\.rootId),
                       ["root", "newer"], "positive control: a readable reply does")
    }

    // MARK: Muted people

    /// `entries` is all a card ever draws, folded or shown.
    func testShowNeverRevealsAMutedPerson() throws {
        for person in [mutedPerson, privatelyMuted] {
            let notes = [note("root"), note("a", "scruples", at: 200, under: "root"), note("p", at: 210, under: "a", by: person),
                         note("pw", "scruples", at: 220, under: "root", by: person), note("x", at: 230, under: "p")]
            let thread = try XCTUnwrap(groups(notes).first { $0.rootId == "root" })
            XCTAssertTrue(thread.foldedIds.contains("a"))
            XCTAssertFalse(thread.entries.contains { $0.note.pubkey == person })
            XCTAssertFalse(hidden(notes[2]) || hidden(notes[3]), "no row either, with the word or without")
        }
    }

    func testAMutedPersonsRepliesMakeNoRow() throws {
        let thread = try XCTUnwrap(groups([note("root"), note("p", "scruples", at: 200, under: "root", by: mutedPerson)]).first)
        XCTAssertNil(thread.folded.rowId)
        XCTAssertEqual(thread.entries.map(\.id), ["root"])
        XCTAssertTrue(groups([note("root", "scruples", by: mutedPerson), note("a", at: 200, under: "root")]).isEmpty,
                      "a thread they started is gone, not a row")
    }

    // MARK: Thread page

    func testThePageDrawsOneRowForTheRepliesBelow() {
        let pool = [note("a", at: 200, under: "root"), note("b", "scruples", at: 300, under: "root"), note("b1", at: 310, under: "b"),
                    note("c", "scruples", at: 400, under: "root"), note("d", at: 500, under: "root")]
        let page = MutedThreadFold.replies(in: pool, under: "root", muted: ["b", "c"])
        XCTAssertEqual(page.pool.map(\.id), ["a", "b", "d"])
        XCTAssertEqual(page.rowId, "b")
        XCTAssertEqual(MutedThreadFold.replies(in: pool, under: "root", muted: []).pool.map(\.id), ["a", "b", "b1", "c", "d"], "shown")
    }

    func testOpenedFromAnyReplyTheFirstPostDecides() {
        let root = note("root", "scruples"), a = note("a", at: 200, under: "root"), b = note("b", at: 300, under: "a")
        XCTAssertTrue(MutedThreadFold.above([root, a, b], root: root, isMuted: hidden).isFolded)
        XCTAssertEqual(MutedThreadFold.above([root, a, b], root: root, isMuted: hidden).shown.map(\.id), [])
        XCTAssertTrue(MutedThreadFold.above([b], root: root, isMuted: hidden).isFolded, "the post between hasn't loaded")
    }

    func testUnderAHiddenReplyThePartAboveItStays() {
        let chain = [note("root"), note("a", at: 200, under: "root"), note("b", "scruples", at: 300, under: "a"), note("c", at: 400, under: "b")]
        let page = MutedThreadFold.above(chain, root: chain[0], isMuted: hidden)
        XCTAssertEqual(page.shown.map(\.id), ["root", "a"])
        XCTAssertTrue(page.isFolded)
        XCTAssertFalse(MutedThreadFold.above(Array(chain.prefix(2)), root: chain[0], isMuted: hidden).isFolded)
    }

    // MARK: One post per row

    private func flat(_ notes: [FeedNote], known: [FeedNote] = []) -> MutedThreadFold.Flat {
        MutedThreadFold.flat(notes, isMuted: hidden) { id in (notes + known).first { $0.id == id } }
    }

    func testAPostAloneKeepsItsOwnRow() {
        XCTAssertEqual(flat([note("one", "scruples"), note("two")]), MutedThreadFold.Flat())
    }

    func testAThreadInTheFlatFeedIsOneRowUntilShown() {
        let notes = [note("b", at: 300, under: "a"), note("other"), note("a", at: 200, under: "root"), note("root", "scruples")]
        let fold = flat(notes)
        XCTAssertEqual(fold.rows, ["b"])
        XCTAssertEqual(notes.map(\.id).filter { !fold.leavesOut($0) { _ in false } }, ["b", "other"])
        XCTAssertEqual(notes.map(\.id).filter { !fold.leavesOut($0) { $0 == "root" } }, ["b", "other", "a", "root"])
    }

    func testAnAnswerUnderAFirstPostTheListDoesNotHoldIsFolded() {
        let fold = flat([note("a", at: 200, under: "root")], known: [note("root", "scruples")])
        XCTAssertEqual(fold.rows, ["a"])
        XCTAssertEqual(fold.threads, ["a": "root"])
    }

    // MARK: Wiring

    @MainActor func testShowLastsUntilTheFeedIsLeft() throws {
        let page = try AppSource.read("Views/NoteDetail/NoteDetailView+MutedWords.swift")
        XCTAssertTrue(page.contains("MutedWordRows."), "the page asks for the word alone, never the person")
        XCTAssertTrue(try AppSource.part(of: "Views/Feed/FeedView+RowDataCache.swift", from: "func regroupForFeedSwitch", to: "\n    }\n")
            .contains("MutedWordReveal.shared.leaveFeed()"))
    }
}
