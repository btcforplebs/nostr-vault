import XCTest
@testable import MediaLogic

/// A try no relay confirmed may still have gone out. The article's `d` stays
/// with its draft, so trying again replaces that post (lost work, A4).
final class ComposerDraftIdentifierTests: XCTestCase {
    private func draft(_ d: String?) -> ComposerDraft {
        var x = ComposerDraft(kind: .article)
        x.title = "T"
        x.identifier = d
        return x
    }

    func testTheIdentifierSurvivesClosingAndReopening() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        ComposerDraftStore(directory: dir).save(draft("t-abc123"), cover: nil, account: "a")
        XCTAssertEqual(ComposerDraftStore(directory: dir).drafts(.article, account: "a").first?.identifier, "t-abc123")
    }

    func testADraftSavedBeforeThisStillOpens() throws {
        let json = try JSONEncoder().encode(draft(nil))
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("identifier"))
        XCTAssertNil(try JSONDecoder().decode(ComposerDraft.self, from: json).identifier)
    }

    func testAFirstTryIsWorthSaving() {
        XCTAssertFalse(draft(nil).sameContent(as: draft("t-abc123")))
    }

    func testDiscardingEditsKeepsTheIdentifier() {
        var edited = draft("t-abc123")
        edited.title = "Edited"
        let back = draft(nil).putBack(after: edited)
        XCTAssertEqual(back.title, "T")
        XCTAssertEqual(back.identifier, "t-abc123")
        XCTAssertEqual(draft("old").putBack(after: nil).identifier, "old")
    }
}
