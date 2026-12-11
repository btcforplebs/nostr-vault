import XCTest
@testable import MediaLogic

/// Following's 100-author filters, per-relay page cursors and gap rounds
/// (Logen 2026-12-10, RESEARCH/NV_FOLLOWING_GAPS_APPLE_2026_12_10.md).
final class FollowingChunkPagingTests: XCTestCase {
    private let authors = (0..<1067).map { String(format: "%064x", $0) }

    // MARK: Chunks

    /// 1,067 follows → 11 filters of at most 100, sorted and de-duplicated,
    /// so the same follow set always splits the same way.
    func testChunksAreAtMostOneHundredSortedAndStable() {
        let chunks = FeedAuthorChunks.chunks(authors.reversed() + [authors[0]])
        XCTAssertEqual(chunks.count, 11)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= FeedAuthorChunks.maxAuthors })
        XCTAssertEqual(chunks.flatMap { $0 }, authors)
        XCTAssertEqual(chunks, FeedAuthorChunks.chunks(authors.shuffled()))
        XCTAssertEqual(FeedAuthorChunks.chunks([]), [])
    }

    /// Each filter is the base with its own authors and, when given, its own
    /// `until`; the base's limit stays on every one (relays apply it per filter).
    func testFiltersCopyTheBaseWithTheirOwnAuthorsAndUntil() {
        let chunks = [["a", "b"], ["c"]]
        let filters = FeedAuthorChunks.filters(base: ["kinds": [1], "limit": 500, "since": 10],
                                               chunks: chunks, until: [99, nil])
        XCTAssertEqual(filters.count, 2)
        XCTAssertEqual(filters[0]["authors"] as? [String], ["a", "b"])
        XCTAssertEqual(filters[1]["authors"] as? [String], ["c"])
        XCTAssertEqual(filters[0]["until"] as? Int64, 99)
        XCTAssertNil(filters[1]["until"])
        XCTAssertTrue(filters.allSatisfy { $0["limit"] as? Int == 500 })
    }

    // MARK: Next page per chunk

    func testFullAnswerPagesFromItsOwnOldestNote() {
        XCTAssertEqual(FeedChunkNext.after(count: 500, limit: 500, oldest: 1_000, since: 100, until: nil), .until(1_000))
    }

    func testShortAnswerCoveredTheWindowSoTheNextStartsBelowSince() {
        XCTAssertEqual(FeedChunkNext.after(count: 12, limit: 500, oldest: 1_000, since: 100, until: nil), .until(99))
    }

    func testShortAnswerWithNoLowerBoundIsDone() {
        XCTAssertEqual(FeedChunkNext.after(count: 12, limit: 500, oldest: 1_000, since: 0, until: 5_000), .done)
        XCTAssertEqual(FeedChunkNext.after(count: 0, limit: 500, oldest: nil, since: 0, until: 5_000), .done)
    }

    /// More than `limit` notes in one second would ask the same window
    /// forever: step past that second.
    func testAFullSecondStepsPastItself() {
        XCTAssertEqual(FeedChunkNext.after(count: 500, limit: 500, oldest: 5_000, since: 0, until: 5_000), .until(4_999))
    }

    // MARK: Windows and cursors

    private func notes(_ windows: FeedChunkWindows, relay: String, sub: String, author: String,
                       count: Int, newest: Int64) {
        for i in 0..<count {
            windows.record(relay: relay, subId: sub, author: author, createdAt: newest - Int64(i))
        }
    }

    /// The paging hole: relay A filled chunk 0 back to 10,501 and chunk 1
    /// only to 8,000. Each chunk's next page starts at its own oldest note,
    /// not the oldest note anywhere; a short chunk starts below `since`.
    func testFirstPageSetsEachChunksOwnCursor() {
        let w = FeedChunkWindows()
        let chunks = [["a"], ["b"], ["c"]]
        w.open(relay: "wss://a", subId: "feed-1-a", kind: .first, chunks: chunks, limit: 500, since: 1_000)
        notes(w, relay: "wss://a", sub: "feed-1-a", author: "a", count: 500, newest: 11_000)
        notes(w, relay: "wss://a", sub: "feed-1-a", author: "b", count: 20, newest: 9_000)
        // "c" sent nothing; a stranger's note counts for no chunk.
        notes(w, relay: "wss://a", sub: "feed-1-a", author: "zz", count: 3, newest: 9_000)
        XCTAssertEqual(w.close(relay: "wss://a", subId: "feed-1-a"), [])
        XCTAssertEqual(w.pageUntils(relay: "wss://a", chunks: chunks, fallback: 7), [10_501, 999, 999])
        // The page client's key is `page-<url>`: same cursors.
        XCTAssertEqual(w.pageUntils(relay: "page-wss://a", chunks: chunks, fallback: 7), [10_501, 999, 999])
        // Another relay knows nothing yet: the shared fallback.
        XCTAssertEqual(w.pageUntils(relay: "wss://b", chunks: chunks, fallback: 7), [7, 7, 7])
    }

    /// An older page moves the cursors on, and a chunk with nothing older is
    /// left out of later pages.
    func testOlderPagesMoveOnAndFinishedChunksDropOut() {
        let w = FeedChunkWindows()
        let chunks = [["a"], ["b"]]
        w.open(relay: "page-wss://a", subId: "feed-1-a", kind: .page, chunks: chunks,
               asked: [0: 5_000, 1: 5_000], limit: 500, since: 0)
        notes(w, relay: "page-wss://a", sub: "feed-1-a", author: "a", count: 500, newest: 4_900)
        notes(w, relay: "page-wss://a", sub: "feed-1-a", author: "b", count: 3, newest: 4_900)
        w.close(relay: "page-wss://a", subId: "feed-1-a")
        XCTAssertEqual(w.pageUntils(relay: "wss://a", chunks: chunks, fallback: 1), [4_401, nil])
    }

    /// A new follow set splits differently, so its cursors don't apply.
    func testDifferentChunksFallBack() {
        let w = FeedChunkWindows()
        w.open(relay: "wss://a", subId: "s", kind: .first, chunks: [["a"]], limit: 500, since: 1_000)
        w.close(relay: "wss://a", subId: "s")
        XCTAssertEqual(w.pageUntils(relay: "wss://a", chunks: [["a", "b"]], fallback: 42), [42])
    }

    /// No EOSE (CLOSED, timeout): nothing moves.
    func testUnansweredWindowMovesNothing() {
        let w = FeedChunkWindows()
        w.open(relay: "wss://a", subId: "s", kind: .first, chunks: [["a"]], limit: 500, since: 1_000)
        w.close(relay: "wss://a", subId: "s")
        w.open(relay: "page-wss://a", subId: "s", kind: .page, chunks: [["a"]], asked: [0: 999], limit: 500, since: 0)
        notes(w, relay: "page-wss://a", sub: "s", author: "a", count: 2, newest: 900)
        w.close(relay: "page-wss://a", subId: "s", answered: false)
        XCTAssertEqual(w.pageUntils(relay: "wss://a", chunks: [["a"]], fallback: 1), [999])
    }

    // MARK: Gap on reopen

    /// Reopened after a while: the resume REQ (since the newest note held)
    /// came back full for chunk 0, so the notes between the reopen point and
    /// its oldest are asked in a gap round, and again while it stays full,
    /// up to `maxGapRounds`. A short chunk has no gap. Scroll-back cursors
    /// are not touched.
    func testCappedResumeAsksGapRoundsUntilShortOrTheRoundCap() {
        let w = FeedChunkWindows()
        let chunks = [["a"], ["b"]]
        w.open(relay: "wss://a", subId: "first", kind: .first, chunks: chunks, limit: 500, since: 100)
        w.close(relay: "wss://a", subId: "first")
        let before = w.pageUntils(relay: "wss://a", chunks: chunks, fallback: 1)

        w.open(relay: "wss://a", subId: "feed-2-a", kind: .resume, chunks: chunks, limit: 500, since: 50_000)
        notes(w, relay: "wss://a", sub: "feed-2-a", author: "a", count: 500, newest: 90_000)
        notes(w, relay: "wss://a", sub: "feed-2-a", author: "b", count: 5, newest: 90_000)
        var gaps = w.close(relay: "wss://a", subId: "feed-2-a")
        XCTAssertEqual(gaps, [.init(chunk: 0, since: 50_000, until: 89_501, round: 1)])

        for round in 1...FeedChunkWindows.maxGapRounds {
            guard let gap = gaps.first else { return XCTFail("no gap round \(round)") }
            let sub = "gap\(round)-feed-2-a"
            let asked = Dictionary(uniqueKeysWithValues: gaps.map { ($0.chunk, Optional($0.until)) })
            w.open(relay: "wss://a", subId: sub, kind: .gap(round: round), chunks: chunks, asked: asked,
                   limit: 500, since: 50_000)
            notes(w, relay: "wss://a", sub: sub, author: "a", count: 500, newest: gap.until)
            gaps = w.close(relay: "wss://a", subId: sub)
            if round < FeedChunkWindows.maxGapRounds {
                XCTAssertEqual(gaps.map(\.round), [round + 1])
            }
        }
        XCTAssertEqual(gaps, [], "stops after maxGapRounds")
        XCTAssertEqual(w.pageUntils(relay: "wss://a", chunks: chunks, fallback: 1), before)
    }

    func testShortGapRoundEndsTheGap() {
        let w = FeedChunkWindows()
        w.open(relay: "wss://a", subId: "g", kind: .gap(round: 1), chunks: [["a"]], asked: [0: 80_000],
               limit: 500, since: 50_000)
        notes(w, relay: "wss://a", sub: "g", author: "a", count: 40, newest: 80_000)
        XCTAssertEqual(w.close(relay: "wss://a", subId: "g"), [])
    }

    // MARK: Refusals

    func testRefusalVersusTryLater() {
        XCTAssertTrue(FeedChunkWindows.isRefusal("kind not allowed: 1"))
        XCTAssertTrue(FeedChunkWindows.isRefusal("restricted: not a member"))
        XCTAssertTrue(FeedChunkWindows.isRefusal("auth-required: paid relay"))
        XCTAssertFalse(FeedChunkWindows.isRefusal(
            "ERROR: rate-limited: read bandwidth budget exhausted (1048570 bytes/min per IP)"))
        XCTAssertFalse(FeedChunkWindows.isRefusal("error: shutting down"))
        // Unknown or one-off errors are not refusals (Tron, #3466).
        XCTAssertFalse(FeedChunkWindows.isRefusal("error: internal"))
        XCTAssertFalse(FeedChunkWindows.isRefusal("duplicate: already have this subscription"))
        XCTAssertFalse(FeedChunkWindows.isRefusal(""))
        XCTAssertTrue(FeedChunkWindows.isRefusal("blocked: you are banned"))
    }

    // MARK: Page and resume at once (Tron, #3466)

    /// Reopened (resume REQ in flight on the relay's socket) and scrolled
    /// (page REQ on its `page-` client, same sub id). The two windows stay
    /// apart: the resume's short EOSE must not close the page window as
    /// empty, which marked every chunk `.done` and stopped scroll-back.
    func testAPageDuringAResumeKeepsItsOwnWindow() {
        let w = FeedChunkWindows()
        let chunks = [["a"], ["b"]]
        w.open(relay: "wss://a", subId: "feed-1-a", kind: .first, chunks: chunks, limit: 500, since: 1_000)
        notes(w, relay: "wss://a", sub: "feed-1-a", author: "a", count: 500, newest: 11_000)
        notes(w, relay: "wss://a", sub: "feed-1-a", author: "b", count: 500, newest: 11_000)
        w.close(relay: "wss://a", subId: "feed-1-a")

        w.open(relay: "wss://a", subId: "feed-1-a", kind: .resume, chunks: chunks, limit: 500, since: 50_000)
        w.open(relay: "page-wss://a", subId: "feed-1-a", kind: .page, chunks: chunks,
               asked: [0: 10_501, 1: 10_501], limit: 500, since: 0)
        notes(w, relay: "wss://a", sub: "feed-1-a", author: "a", count: 3, newest: 60_000)
        XCTAssertEqual(w.close(relay: "wss://a", subId: "feed-1-a"), [])
        // The page is still open and counts its own notes.
        notes(w, relay: "page-wss://a", sub: "feed-1-a", author: "a", count: 500, newest: 10_501)
        notes(w, relay: "page-wss://a", sub: "feed-1-a", author: "b", count: 500, newest: 10_501)
        w.close(relay: "page-wss://a", subId: "feed-1-a")
        XCTAssertEqual(w.pageUntils(relay: "wss://a", chunks: chunks, fallback: 1), [10_002, 10_002])
    }
}
