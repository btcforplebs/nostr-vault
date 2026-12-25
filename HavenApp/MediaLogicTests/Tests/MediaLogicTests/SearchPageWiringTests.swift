import XCTest

/// The search pages need SwiftUI and the whole app, so their wiring is read
/// from source: each check fails on the code before the 2026-12-25 fixes.
final class SearchPageWiringTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("HavenApp/" + path), encoding: .utf8)
    }

    /// Audit 1: every cut to 200 goes through SearchOwnNotes.ranked.
    func testEveryCutDropsYourOwnNotesFirst() throws {
        for path in ["Services/GlobalSearchSession.swift", "Views/Search/SearchView+Instant.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("SearchOwnNotes.ranked("), path)
            XCTAssertFalse(text.contains("GlobalSearchRanking.rankNotes("), path)
        }
        XCTAssertTrue(try source("Services/Nostr/NostrService+Search.swift")
            .contains("request.ownNoteAuthors = ConfigService.shared.allAccountHexes"))
    }

    /// Audit 9: a key press must not empty the row of source chips.
    func testTheSourceRowStaysWhileTyping() throws {
        let text = try source("Views/Search/SearchView+Instant.swift")
        XCTAssertFalse(text.contains("globalSources = []"))
        XCTAssertTrue(text.contains("globalSources = nostrService.plannedSearchSources("))
    }

    /// Audit 4: your own posts land before the wait for likes and bookmarks.
    func testTheVaultShowsYourPostsBeforeWaitingForTheRest() throws {
        let text = try source("Views/Vault/VaultSearchBar.swift")
        let parts = text.components(separatedBy: "await extra.value")
        XCTAssertEqual(parts.count, 3, "the relay walk and the in-memory search")
        for part in parts.dropLast() { XCTAssertTrue(part.suffix(700).contains("as: .searching")) }
    }

    /// Audit 13: people only their bio matched sit under the notes.
    func testBioMatchesAreBelowTheNotes() throws {
        let text = try source("Views/Search/SearchView+Results.swift")
        let notes = try XCTUnwrap(text.range(of: "ForEach(searchResults.notes)"))
        let bios = try XCTUnwrap(text.range(of: "ForEach(searchResults.bioUsers"))
        XCTAssertLessThan(notes.lowerBound, bios.lowerBound)
    }
}
