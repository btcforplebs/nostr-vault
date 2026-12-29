import XCTest
@testable import MediaLogic

/// The Vault page after an account switch, and at the bottom of its list. The
/// page can't be built here, so this reads its source.
final class VaultAccountSwitchTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func part(_ path: String, from start: String, to end: String) throws -> String {
        let code = try source(path)
        let from = try XCTUnwrap(code.range(of: start), start)
        let to = try XCTUnwrap(code.range(of: end, range: from.upperBound..<code.endIndex), end)
        return String(code[from.lowerBound..<to.lowerBound])
    }

    /// Both bodies (iPhone and Mac) page once a fetch the bottom row waited on ends.
    func testBothPagesLoadOlderWhenTheFetchEnds() throws {
        for path in ["Views/Vault/VaultView.swift", "Views/Vault/VaultView+Content.swift"] {
            let fetched = try part(path, from: ".onChange(of: nostrService.isFetching)", to: ".onChange(of: nostrService.vaultStoreReading)")
            XCTAssertTrue(fetched.contains("bottomPaging.fetchEnded(), viewMode == .activity { loadMoreActivity() }"), path)
        }
    }

    func testAnAccountSwitchDropsTheOldAccountsSearchAndWalletZaps() throws {
        let switched = try part("Views/Vault/VaultView+ListSwap.swift", from: "func listSwapAccountSwitched()", to: "\n    }\n")
        XCTAssertTrue(switched.contains("if isSearchActive { closeVaultSearch() }"))
        XCTAssertTrue(switched.contains("clearGivenZapsFromWallet()"))
        for path in ["Views/Vault/VaultView.swift", "Views/Vault/VaultView+Content.swift"] {
            let onSwitch = try part(path, from: ".onChange(of: configService.config.activeAccountNpub)", to: ".onChange(of: nostrService.isFetching)")
            XCTAssertTrue(onSwitch.contains("listSwapAccountSwitched()"), path)
        }
    }

    /// The account switched to is read at once, and the old read can neither
    /// end the new one's spinner nor put its zaps on screen.
    func testAWalletReadForTheOldAccountDoesNotCount() throws {
        let read = try part("Views/Vault/VaultNetworking.swift", from: "func fetchGivenZapsFromWallet()", to: "/// Nothing \"given\" on screen")
        XCTAssertFalse(read.contains("!walletGivenLoading"))
        XCTAssertTrue(read.contains("if walletGivenKey == key {\n                    walletGivenLoading = false"))
        let show = try XCTUnwrap(read.range(of: "walletGivenNotes = notes"))
        XCTAssertTrue(read[..<show.lowerBound].contains("guard walletGivenKey == key else { return }"))
    }
}
