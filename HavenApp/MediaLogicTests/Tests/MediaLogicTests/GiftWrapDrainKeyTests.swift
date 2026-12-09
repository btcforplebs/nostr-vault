import XCTest
@testable import MediaLogic

/// One key lookup per DM backlog, dropped when Remove Local Key runs.
@MainActor
final class GiftWrapDrainKeyTests: XCTestCase {
    private struct NoKey: Error {}

    func testLooksUpOncePerDrain() async throws {
        let key = GiftWrapDrainKey()
        var lookups = 0
        for _ in 0..<5 {
            let got = try await key.privateKey(isBunker: { false }) { lookups += 1; return "k1" }
            XCTAssertEqual(got, "k1")
        }
        XCTAssertEqual(lookups, 1)
    }

    func testBunkerGetsNoKey() async throws {
        let key = GiftWrapDrainKey()
        let got = try await key.privateKey(isBunker: { true }) { XCTFail("no lookup for a bunker"); return "k" }
        XCTAssertNil(got)
    }

    /// Remove Local Key mid-backlog: the rest of the backlog asks again and
    /// finds no key, never the kept one.
    func testRemoveLocalKeyDropsTheKeptKey() async throws {
        let key = GiftWrapDrainKey()
        var stored: String? = "k1"
        func lookUp() throws -> String {
            guard let stored else { throw NoKey() }
            return stored
        }
        let first = try await key.privateKey(isBunker: { false }) { try lookUp() }
        XCTAssertEqual(first, "k1")

        stored = nil
        GiftWrapDrainKey.localKeyRemoved()
        do {
            _ = try await key.privateKey(isBunker: { false }) { try lookUp() }
            XCTFail("the deleted key was used")
        } catch is NoKey {}
        // Still no key on the next wrap: a failed lookup is not kept.
        do {
            _ = try await key.privateKey(isBunker: { false }) { try lookUp() }
            XCTFail("the deleted key was used")
        } catch is NoKey {}
    }

    /// Removed with a bunker to fall back on: the rest go to the bunker.
    func testRemoveLocalKeyFallsBackToTheBunker() async throws {
        let key = GiftWrapDrainKey()
        var bunker = false
        _ = try await key.privateKey(isBunker: { bunker }) { "k1" }
        bunker = true
        GiftWrapDrainKey.localKeyRemoved()
        let got = try await key.privateKey(isBunker: { bunker }) { XCTFail("no lookup for a bunker"); return "k1" }
        XCTAssertNil(got)
    }

    /// Removed while the lookup was running: the key it returns is the
    /// deleted one, so it is looked up again.
    func testRemovalDuringTheLookupIsNotKept() async throws {
        let key = GiftWrapDrainKey()
        var lookups = 0
        let got = try await key.privateKey(isBunker: { false }) {
            lookups += 1
            if lookups == 1 {
                GiftWrapDrainKey.localKeyRemoved()
                return "old"
            }
            return "new"
        }
        XCTAssertEqual(got, "new")
        XCTAssertEqual(lookups, 2)
    }

    /// Both ways a local key is deleted tell the drains.
    func testRemoveLocalKeyTellsTheDrain() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp").standardized
        let view = try String(contentsOf: app.appendingPathComponent("Views/Settings/AccountDetailView.swift"), encoding: .utf8)
        let config = try String(contentsOf: app.appendingPathComponent("Services/ConfigService.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("GiftWrapDrainKey.localKeyRemoved()"))
        XCTAssertTrue(config.contains("GiftWrapDrainKey.localKeyRemoved()"))
    }
}
