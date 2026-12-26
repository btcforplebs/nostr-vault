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
        let text = try source("Views/Vault/VaultSearchModel.swift")
        let parts = text.components(separatedBy: "await extra.value")
        XCTAssertEqual(parts.count, 3, "the relay walk and the in-memory search")
        for part in parts.dropLast() { XCTAssertTrue(part.suffix(700).contains(".searching)")) }
    }

    /// Every account's posts are searched, and each row says whose it is.
    func testTheVaultSearchesEveryAccount() throws {
        XCTAssertTrue(try source("Views/Vault/VaultToolbar.swift").contains(".init(accounts: vaultAccountHexes"))
        XCTAssertTrue(try source("Views/Vault/VaultSearchModel.swift").contains("authors: accounts)"))
        XCTAssertTrue(try source("Views/Vault/VaultSearchResults.swift").contains("VaultSearchAccountTag(accounts: accounts)"))
    }

    /// Nobody's private bookmarks are opened for a search: a signer app would
    /// ask, and another account's key isn't in use.
    func testTheSearchNeverOpensAPrivateList() throws {
        let text = try source("Services/VaultOwnStuffLoader.swift")
        for call in ["decrypt", "privateEntries()", ".refresh(", ".events(for:"] {
            XCTAssertFalse(text.replacingOccurrences(of: "nothing here decrypts", with: "").contains(call), call)
        }
        XCTAssertTrue(text.contains("bookmarks.openedPrivate[account]"))
        // What is asked of relays is the public ids only.
        let relays = try XCTUnwrap(text.components(separatedBy: "// MARK: - From relays").last)
        XCTAssertFalse(relays.contains("openedPrivate"))
        XCTAssertFalse(relays.contains("hidden"))
    }

    /// Audit 2: likes are read page by page, not in one read of 1,500.
    func testLikesAreReadInPages() throws {
        let text = try source("Services/VaultOwnStuffLoader.swift")
        XCTAssertFalse(text.contains("1500"))
        XCTAssertTrue(text.contains("VaultOwnStuff.everyPage("))
    }

    /// Audit 13: people only their bio matched sit under the notes.
    func testBioMatchesAreBelowTheNotes() throws {
        let text = try source("Views/Search/SearchView+Results.swift")
        let notes = try XCTUnwrap(text.range(of: "ForEach(searchResults.notes)"))
        let bios = try XCTUnwrap(text.range(of: "ForEach(searchResults.bioUsers"))
        XCTAssertLessThan(notes.lowerBound, bios.lowerBound)
    }
}
