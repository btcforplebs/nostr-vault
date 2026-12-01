import XCTest
@testable import MediaLogic

/// A quote draft reopened after a restart (quoted note not in memory) stays
/// a quote: the stand-in from its saved tags writes the same q tag again.
final class DraftQuoteTests: XCTestCase {
    private let quoted = String(repeating: "e", count: 64)
    private let author = String(repeating: "a", count: 64)
    private let hint = "wss://relay.example"

    /// Save → restart (only the saved tags remain) → reopen → autosave.
    private func reopenAndResave(kind: Int) -> [[String]] {
        let saved = [["d", "x"], ["k", "1"]] + DraftQuote.tags(id: quoted, pubkey: author, kind: kind, relayHint: hint)
        let qTag = saved.first { $0[0] == "q" }!
        let standIn = DraftQuote.standIn(quoteId: qTag[1], quotePubkey: qTag[3], tags: saved, createdAt: Date())
        XCTAssertNotNil(standIn)
        guard let standIn else { return [] }
        return DraftQuote.tags(id: standIn.id, pubkey: standIn.pubkey, kind: standIn.kind, relayHint: hint)
    }

    func testRestartReopenKeepsTheQTag() {
        let tags = reopenAndResave(kind: 1)
        XCTAssertEqual(tags.first { $0[0] == "q" }, ["q", quoted, hint, author])
    }

    func testStandInKeepsTheQuotedKind() {
        // A quoted comment (1111) must not come back as a kind 1 nevent.
        XCTAssertEqual(reopenAndResave(kind: 1111).first { $0[0] == DraftQuote.kindTag }, [DraftQuote.kindTag, "1111"])
    }

    func testOlderDraftsWithoutTheKindTagFallBackToOne() {
        let standIn = DraftQuote.standIn(quoteId: quoted, quotePubkey: author, tags: [["k", "1111"], ["q", quoted, "", author]], createdAt: Date())
        XCTAssertEqual(standIn?.kind, 1)
    }

    func testNoStandInWithoutAuthor() {
        XCTAssertNil(DraftQuote.standIn(quoteId: quoted, quotePubkey: nil, tags: [], createdAt: Date()))
        XCTAssertNil(DraftQuote.standIn(quoteId: nil, quotePubkey: author, tags: [], createdAt: Date()))
    }
}
