import XCTest
@testable import MediaLogic

/// Someone blocked privately showed "Block", and tapping it put them in the
/// public tags for anyone to read.
final class PrivateBlockStaysPrivateTests: XCTestCase {
    private func npub(_ c: Character) -> String { Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex(c))!)! }
    private func hex(_ c: Character) -> String { String(repeating: c, count: 64) }

    func testAPrivateBlockIsLeftOutOfAPublicOne() {
        let plan = PublicBlockEdit.plan(add: ["a", "b"], remove: [], waiting: UnpublishedBlocks(), sealed: ["b"])
        XCTAssertEqual(plan, PublicBlockEdit(add: ["a"], remove: [], alreadyPrivate: ["b"]))
        var waiting = UnpublishedBlocks()
        waiting.block("b")
        XCTAssertEqual(PublicBlockEdit.plan(add: ["a"], remove: [], waiting: waiting, sealed: ["b"])?.add, ["a"], "nor one that waited")
    }

    func testNothingIsMadePublicWhileThePrivatePartCantBeRead() {
        XCTAssertNil(PublicBlockEdit.plan(add: ["a"], remove: [], waiting: UnpublishedBlocks(), sealed: nil))
    }

    func testBlockingPrivatelyTakesBackAnUnsentPublicBlock() {
        var c = HavenConfig()
        let me = npub("1")
        c.ownerNpub = me
        c.blockedNpubsPerAccount = [me: []]
        _ = c.block(npub("a"), for: me)
        c.willBlockPrivately([hex("a")], for: me)
        XCTAssertEqual(c.unpublishedBlocksPerAccount[me]?.blocked, [], "never sent as a public block now")
        XCTAssertEqual(c.publishableBlocks(of: me), [], "nor in a first list")
        _ = c.applyPublishedBlocks([], signedAt: 200, for: me)
        XCTAssertEqual(c.publicBlocks(of: me), [npub("a")], "still blocked here until the private one is out")
        c.didBlockPrivately([hex("a")], for: me)
        XCTAssertEqual(c.publicBlocks(of: me), [])
        XCTAssertNil(c.unpublishedBlocksPerAccount[me])
    }

    func testEveryWayInKnowsPrivateBlocks() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        func source(_ path: String) throws -> String { try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8) }
        for path in ["Views/Profile/PersonProfileView.swift", "Services/SharePortal/Handlers/ProfileShareHandler.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("activeAccountBlockedHexPubkeys)"), path)
            XCTAssertFalse(text.contains("blockedNpubsPerAccount"), path)
        }
        let block = try XCTUnwrap(source("Services/ConfigService.swift").components(separatedBy: "func blockProfile(").last?
            .components(separatedBy: "func unblockProfile(").first)
        let asked = try XCTUnwrap(block.range(of: "guard !isBlockedPrivately(npub, for: targetNpub)"))
        XCTAssertLessThan(asked.lowerBound, try XCTUnwrap(block.range(of: "config.block(npub")).lowerBound)
        let publish = try source("Services/Nostr/NostrService+ListPublishing.swift")
        let planned = try XCTUnwrap(publish.range(of: "PublicBlockEdit.plan(add: adding, remove: removing, waiting: waiting, sealed: sealed)"))
        XCTAssertLessThan(planned.lowerBound, try XCTUnwrap(publish.range(of: "add: edit.add.sorted()")).lowerBound)
    }
}
