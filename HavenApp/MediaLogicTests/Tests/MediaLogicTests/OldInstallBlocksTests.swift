import XCTest
@testable import MediaLogic

/// Before each account had its own list, the owner's blocks were only in
/// `blacklistedNpubs`. The first new block started an empty list and dropped them.
final class OldInstallBlocksTests: XCTestCase {
    private func hex(_ c: Character) -> String { String(repeating: c, count: 64) }
    private func npub(_ c: Character) -> String { Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex(c))!)! }

    private func oldInstall() -> HavenConfig {
        var c = HavenConfig()
        c.ownerNpub = npub("1")
        c.blacklistedNpubs = [npub("a"), npub("b")]
        return c
    }

    func testTheFirstBlockKeepsTheOnesBefore() {
        var c = oldInstall()
        XCTAssertTrue(c.block(npub("c"), for: c.ownerNpub))
        XCTAssertEqual(Set(c.publicBlocks(of: c.ownerNpub)), [npub("a"), npub("b"), npub("c")])
        // The list is read back holding only the new one.
        _ = c.applyPublishedBlocks([npub("c")], signedAt: 200, for: c.ownerNpub)
        XCTAssertEqual(Set(c.publicBlocks(of: c.ownerNpub)), [npub("a"), npub("b"), npub("c")])
    }

    func testTheOldOnesStayOnThisDevice() {
        var c = oldInstall()
        _ = c.block(npub("c"), for: c.ownerNpub)
        XCTAssertEqual(c.publishableBlocks(of: c.ownerNpub), [npub("c")])
        XCTAssertEqual(c.unpublishedBlocksPerAccount[c.ownerNpub]?.blocked, [hex("c")])
        XCTAssertTrue(c.unblock(npub("a"), for: c.ownerNpub), "and can be unblocked")
        XCTAssertEqual(Set(c.publicBlocks(of: c.ownerNpub)), [npub("b"), npub("c")])
    }

    /// The vault has one block file for every account, read back at launch.
    func testAnotherAccountsBlocksNeverBecomeTheOwners() {
        var c = oldInstall()
        c.blockedNpubsPerAccount = [npub("2"): [npub("d")]]
        c.blacklistedNpubs = c.ownerBlocks(inVaultFile: [npub("a"), npub("b"), npub("d")])
        XCTAssertEqual(c.publicBlocks(of: c.ownerNpub), [npub("a"), npub("b")])
        _ = c.block(npub("c"), for: c.ownerNpub)
        XCTAssertEqual(c.ownerBlocks(inVaultFile: [npub("d")]), c.publicBlocks(of: c.ownerNpub), "an owner with a list of their own keeps it")
        XCTAssertFalse(c.publicBlocks(of: c.ownerNpub).contains(npub("d")))
        XCTAssertEqual(c.publicBlocks(of: npub("3")), [], "only the owner has an old list")
    }

    func testLaunchReadsTheFileThatWay() throws {
        let service = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp/Services/ConfigService.swift")
        XCTAssertTrue(try String(contentsOf: service, encoding: .utf8).contains("config.blacklistedNpubs = config.ownerBlocks(inVaultFile: list)"))
    }
}
