import XCTest
@testable import MediaLogic

/// A block that couldn't be published used to be undone by the next read of
/// the published list, which replaced this device's blocks.
final class UnpublishedBlocksTests: XCTestCase {
    private func npub(_ c: Character) -> String { Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex(c))!)! }
    private func hex(_ c: Character) -> String { String(repeating: c, count: 64) }
    private var me: String { npub("1") }
    private var work: String { npub("2") }

    private func config() -> HavenConfig {
        var c = HavenConfig()
        c.ownerNpub = me
        c.whitelistedNpubs = [work]
        c.blockedNpubsPerAccount = [me: [npub("a")], work: [npub("b")]]
        c.blacklistedNpubs = [npub("a")]
        c.blockedNpubsLastSyncTimestamp = [me: 100, work: 100]
        return c
    }

    func testABlockThatWasNotPublishedSurvivesTheNextListCheck() {
        var c = config()
        XCTAssertTrue(c.block(npub("c"), for: me))
        for at in [100, 200] as [Int64] {
            _ = c.applyPublishedBlocks([npub("a")], signedAt: at, for: me)
            XCTAssertEqual(Set(c.publicBlocks(of: me)), [npub("a"), npub("c")])
            XCTAssertEqual(Set(c.blacklistedNpubs), [npub("a"), npub("c")], "the vault keeps blocking them too")
        }
        XCTAssertEqual(c.unpublishedBlocksPerAccount[me]?.blocked, [hex("c")], "still to be sent")
    }

    func testAnUnblockThatWasNotPublishedStaysToo() {
        var c = config()
        XCTAssertTrue(c.unblock(npub("a"), for: me))
        _ = c.applyPublishedBlocks([npub("a"), npub("d")], signedAt: 200, for: me)
        XCTAssertEqual(c.publicBlocks(of: me), [npub("d")])
    }

    func testOnceTheListShowsItTheListDecidesAgain() {
        var c = config()
        _ = c.block(npub("c"), for: me)
        _ = c.applyPublishedBlocks([npub("a"), npub("c")], signedAt: 200, for: me)
        XCTAssertNil(c.unpublishedBlocksPerAccount[me])
        // An older copy from a slower relay changes nothing.
        XCTAssertFalse(c.applyPublishedBlocks([npub("a")], signedAt: 150, for: me).shown)
        XCTAssertEqual(Set(c.publicBlocks(of: me)), [npub("a"), npub("c")])
        // Unblocked in another app.
        _ = c.applyPublishedBlocks([npub("a")], signedAt: 300, for: me)
        XCTAssertEqual(c.publicBlocks(of: me), [npub("a")])
    }

    func testNothingReachesAnotherAccount() {
        var c = config()
        _ = c.block(npub("c"), for: work)
        _ = c.applyPublishedBlocks([npub("a")], signedAt: 200, for: me)
        XCTAssertEqual(c.publicBlocks(of: me), [npub("a")])
        XCTAssertEqual(c.blacklistedNpubs, [npub("a")])
        XCTAssertNil(c.unpublishedBlocksPerAccount[me])
        _ = c.applyPublishedBlocks([npub("b")], signedAt: 200, for: work)
        XCTAssertEqual(Set(c.publicBlocks(of: work)), [npub("b"), npub("c")])
        c.removeAccountEntries(npub: work)
        XCTAssertNil(c.unpublishedBlocksPerAccount[work])
    }

    func testAListEveryRelayRefusedIsUnsentAgain() {
        var c = config()
        _ = c.block(npub("c"), for: me)
        _ = c.applyPublishedBlocks([npub("a"), npub("c")], signedAt: 200, for: me)
        c.blocksRefused(added: [hex("c")], removed: [], for: me)
        _ = c.applyPublishedBlocks([npub("a")], signedAt: 300, for: me)
        XCTAssertEqual(Set(c.publicBlocks(of: me)), [npub("a"), npub("c")])
        // Not when they were unblocked meanwhile.
        _ = c.unblock(npub("c"), for: me)
        c.blocksRefused(added: [hex("c")], removed: [], for: me)
        XCTAssertFalse(c.publicBlocks(of: me).contains(npub("c")))
        XCTAssertEqual(c.unpublishedBlocksPerAccount[me]?.unblocked, [hex("c")])
    }

    /// Signed, then the app closed before any relay took it, and another app
    /// published a newer list meanwhile.
    func testABlockStaysUnsentUntilARelayTakesTheList() {
        var c = config()
        _ = c.block(npub("c"), for: me)
        _ = c.applyPublishedBlocks([npub("a"), npub("c")], signedAt: 200, reachedRelays: false, for: me)
        XCTAssertEqual(c.unpublishedBlocksPerAccount[me]?.blocked, [hex("c")])
        XCTAssertEqual(c.publicBlocks(of: me).filter { $0 == npub("c") }.count, 1)
        var closed = c
        _ = closed.applyPublishedBlocks([npub("a"), npub("d")], signedAt: 300, for: me)
        XCTAssertEqual(Set(closed.publicBlocks(of: me)), [npub("a"), npub("c"), npub("d")])
        // Taken: an unblock in another app counts again.
        c.blocksAccepted([npub("a"), npub("c")], for: me)
        XCTAssertNil(c.unpublishedBlocksPerAccount[me])
        _ = c.applyPublishedBlocks([npub("a")], signedAt: 300, for: me)
        XCTAssertEqual(c.publicBlocks(of: me), [npub("a")])
    }

    func testBothListWritersWaitForARelay() throws {
        let nostr = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp/Services/Nostr")
        for file in ["NostrService+ListPublishing.swift", "NostrService+MutedWords.swift"] {
            let text = try String(contentsOf: nostr.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains("applyOwnMuteList(event, signedHere: true)"), file)
            XCTAssertTrue(text.contains("ownMuteListAccepted(event, for: accountNpub)"), file)
        }
        let publishing = try String(contentsOf: nostr.appendingPathComponent("NostrService+ListPublishing.swift"), encoding: .utf8)
        XCTAssertTrue(publishing.contains("Private block saved on this device only: no relay accepted your list"))
    }

    func testTheyAreKeptAcrossALaunchAndAnOldConfigStillOpens() throws {
        var c = config()
        _ = c.block(npub("c"), for: me)
        let back = try JSONDecoder().decode(HavenConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.unpublishedBlocksPerAccount, c.unpublishedBlocksPerAccount)
        XCTAssertEqual(try JSONDecoder().decode(HavenConfig.self, from: Data("{}".utf8)).unpublishedBlocksPerAccount, [:])
    }

    // MARK: What a change sends

    func testTheNextChangeSendsWhatIsStillWaiting() {
        var waiting = UnpublishedBlocks()
        waiting.block("c")
        waiting.unblock("a")
        XCTAssertEqual(PublicBlockEdit.plan(add: ["d"], remove: [], waiting: waiting, sealed: []),
                       PublicBlockEdit(add: ["c", "d"], remove: ["a"], alreadyPrivate: []))
        // The newest tap wins over what waited.
        XCTAssertEqual(PublicBlockEdit.plan(add: ["a"], remove: ["c"], waiting: waiting, sealed: []),
                       PublicBlockEdit(add: ["a"], remove: ["c"], alreadyPrivate: []))
    }

    func testAWaitingBlockNeverStopsAnUnblock() {
        var waiting = UnpublishedBlocks()
        waiting.block("c")
        XCTAssertEqual(PublicBlockEdit.plan(add: [], remove: ["a"], waiting: waiting, sealed: nil),
                       PublicBlockEdit(add: [], remove: ["a"], alreadyPrivate: []))
    }
}
