import XCTest
@testable import MediaLogic

/// Settings > Relays Save: the relay-list data-loss finds from the
/// 2026-11-28 review (A1, A2, A5). Started from Tidy's proofs.
final class RelayDraftSaveTests: XCTestCase {
    private func key(_ u: String) -> String { RelayMatrix.key(u) }

    // MARK: A1: a Mac Save keeps the other Macs' entries

    func testMacSaveCarriesAnotherVaultsRelayThrough() throws {
        let macA = "wss://maca.example"
        let macAInbox = "wss://maca.example/inbox"
        let macB = "wss://macb.example"
        let vaults = [DesktopVault(id: "a", name: "A", httpsURL: "https://maca.example", order: 0),
                      DesktopVault(id: "b", name: "B", httpsURL: "https://macb.example", order: 1)]
        let others = RelayDraft.otherVaults(vaults, ownRelays: [macA])
        XCTAssertEqual(others.map(\.id), ["b"], "this Mac is never its own Vault entry")

        // What lookupOwnerRelayLists now returns on a Mac.
        let tags = [["r", macA], ["r", macB], ["r", "wss://relay.damus.io"]]
        let split = DesktopVaultsEditing.splitting(tags, in: .relays, vaults: others)
        XCTAssertEqual(split.vault, [["r", macB]])
        let published = RelayDraft.Published(read: [macA, "wss://relay.damus.io"], write: [macA, "wss://relay.damus.io"],
                                             dms: [], relayListKnown: true, dmListKnown: true, vaultRelays: split.vault)
        let lists = RelayMatrix.Lists(read: ["wss://relay.damus.io", macA], write: ["wss://relay.damus.io", macA],
                                      dms: [], search: [], importing: [])
        var s = RelayDraft.start(lists, published: published, pinned: [macA, macAInbox, macB])
        s = RelayDraft.add(s, url: "wss://nostr.land", jobs: [.read])
        let out = try XCTUnwrap(RelayDraft.plan(s, ownRelays: [macA], ownInbox: macAInbox).relayListTags)
        XCTAssertTrue(out.contains { key($0[1]) == key(macB) }, "the other Mac was dropped: \(out)")
        XCTAssertTrue(out.contains { key($0[1]) == key(macA) })
        XCTAssertEqual(out.filter { key($0[1]) == key(macA) }.count, 1)
    }

    // MARK: A2: an unknown 10050 doesn't strip this device's DM relays

    func testUnknownDMListKeepsThisDevicesDMRelays() {
        let dms = ["wss://relay.primal.net", "wss://relay.damus.io", "wss://relay.btcforplebs.com"]
        let lists = RelayMatrix.Lists(read: HavenConfig.starterRelays, write: HavenConfig.starterRelays,
                                      dms: dms, search: [], importing: [])
        let published = RelayDraft.Published(read: ["wss://relay.primal.net", "wss://relay.damus.io"],
                                             write: ["wss://relay.primal.net", "wss://relay.damus.io"],
                                             dms: [], relayListKnown: true, dmListKnown: false)
        var s = RelayDraft.start(lists, published: published)
        s = RelayDraft.toggle(s, key: key("wss://relay.snort.social"), job: .search)
        XCTAssertEqual(Set(s.draft.dms.map(key)), Set(dms.map(key)))
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertNil(plan.dmRelays)
        XCTAssertEqual(plan.dmChanges, [])
        XCTAssertFalse(plan.dmListHeld)
    }

    func testKnownEmptyDMListStillSetsTheJobs() {
        let lists = RelayMatrix.Lists(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                      dms: ["wss://relay.damus.io"], search: [], importing: [])
        let published = RelayDraft.Published(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                             dms: [], relayListKnown: true, dmListKnown: true)
        XCTAssertEqual(RelayDraft.start(lists, published: published).draft.dms, [],
                       "a known empty 10050 is what the owner published")
    }

    func testFoundButUnsettledDMListStillSetsTheJobs() {
        let lists = RelayMatrix.Lists(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                      dms: ["wss://relay.damus.io"], search: [], importing: [])
        let published = RelayDraft.Published(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                             dms: ["wss://nos.lol"], relayListKnown: true, dmListKnown: false)
        let s = RelayDraft.start(lists, published: published)
        XCTAssertEqual(Set(s.draft.dms.map(key)), [key("wss://nos.lol")])
    }

    // MARK: A5: a DM edit kept on this device is stamped

    func testWriteStampsADMEditKeptOnThisDevice() {
        let lists = RelayMatrix.Lists(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                      dms: ["wss://relay.damus.io"], search: [], importing: [])
        let published = RelayDraft.Published(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                             dms: ["wss://relay.damus.io"], relayListKnown: true, dmListKnown: false)
        var s = RelayDraft.start(lists, published: published)
        s = RelayDraft.toggle(s, key: key("wss://relay.damus.io"), job: .dms)
        XCTAssertTrue(RelayDraft.plan(s, ownRelays: [], ownInbox: "").dmListHeld)
        var config = HavenConfig()
        config.dmRelaysUpdatedAt = 100
        config.relayListUpdatedAt = 100
        RelayDraft.write(s, into: &config, now: 500)
        XCTAssertEqual(config.dmRelays, [])
        XCTAssertEqual(config.dmRelaysUpdatedAt, 500)
        XCTAssertEqual(config.relayListUpdatedAt, 100, "Read/Write didn't change")
        // The next launch keeps it over the older published copy.
        XCTAssertNotEqual(HavenConfig.dmInboxSyncAction(local: config.dmRelays, localUpdatedAt: config.dmRelaysUpdatedAt,
                                                        published: ["wss://relay.damus.io"], publishedAt: 300), .adopt)
    }

    func testWriteLeavesStampsAloneWithoutListEdits() {
        let lists = RelayMatrix.Lists(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                      dms: ["wss://relay.damus.io"], search: [], importing: ["wss://relay.damus.io"])
        var s = RelayDraft.start(lists, published: RelayDraft.Published(relayListKnown: true, dmListKnown: true))
        s = RelayDraft.toggle(s, key: key("wss://relay.damus.io"), job: .importing)
        var config = HavenConfig()
        RelayDraft.write(s, into: &config, now: 500)
        XCTAssertNil(config.dmRelaysUpdatedAt)
        XCTAssertNil(config.relayListUpdatedAt)
        XCTAssertEqual(config.importSeedRelays, [])
    }

    // M1 (Tron #2741): Save falls back to the cached 10050, so an unsigned
    // or older copy a relay serves must never reach that cache.
    func testUnsignedDMListNeverReachesCache() {
        XCTAssertFalse(RelayDraft.keepsDMList(signed: false, createdAt: 900, than: nil))
        XCTAssertFalse(RelayDraft.keepsDMList(signed: false, createdAt: 900, than: 100),
                       "a forged newer copy doesn't replace the held one")
    }

    func testOlderDMListDoesNotReplaceHeldOne() {
        XCTAssertTrue(RelayDraft.keepsDMList(signed: true, createdAt: 100, than: nil))
        XCTAssertTrue(RelayDraft.keepsDMList(signed: true, createdAt: 200, than: 100))
        XCTAssertTrue(RelayDraft.keepsDMList(signed: true, createdAt: 100, than: 100))
        XCTAssertFalse(RelayDraft.keepsDMList(signed: true, createdAt: 50, than: 100))
    }

    func testSaveFallbackIgnoresDiskOnlyDMList() {
        // Loaded from disk, no signed copy this session: not trusted.
        XCTAssertEqual(RelayDraft.cachedDMs(["wss://evil.example"], signedAt: nil), [])
        XCTAssertEqual(RelayDraft.cachedDMs(["wss://relay.damus.io"], signedAt: 100), ["wss://relay.damus.io"])
        XCTAssertEqual(RelayDraft.cachedDMs(nil, signedAt: 100), [])
    }

    func testEmptySignedDMListClearsHeldList() {
        // A signed empty 10050 moves the stamp, so the old (maybe disk) list
        // must go with it, or Save's fallback would hand that list back.
        var cache: [String: [String]] = ["owner": ["wss://evil.example"]]
        cache["owner"] = RelayDraft.heldDMs(afterSigned: [])
        XCTAssertNil(cache["owner"])
        XCTAssertEqual(RelayDraft.cachedDMs(cache["owner"], signedAt: 900), [])
        XCTAssertEqual(RelayDraft.heldDMs(afterSigned: ["wss://relay.damus.io"]), ["wss://relay.damus.io"])
    }

    // MARK: A4: a home-network relay added with + is this device's only

    func testAddingANonPublishableRelayIsKeptOnThisDeviceAndShown() {
        let lists = RelayMatrix.Lists(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                      dms: [], search: [], importing: [])
        let published = RelayDraft.Published(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                             dms: [], relayListKnown: true, dmListKnown: true)
        let url = RelayMatrix.relayURL(from: "ws://192.168.1.20:4869")!
        let s = RelayDraft.add(RelayDraft.start(lists, published: published), url: url, jobs: [.read, .write])
        XCTAssertEqual(RelayDraft.changeCount(s), 1)
        XCTAssertEqual(s.layout.last?.section, .defaults)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertNil(plan.relayListTags)
        XCTAssertEqual(plan.localChanges.map { key($0.url) }, [key(url)])
        XCTAssertEqual(plan.localChanges.first?.added, [.read, .write])
    }

    func testAddingAPublicRelayStillGoesInYours() {
        let published = RelayDraft.Published(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                             relayListKnown: true, dmListKnown: true)
        let lists = RelayMatrix.Lists(read: ["wss://relay.damus.io"], write: ["wss://relay.damus.io"],
                                      dms: [], search: [], importing: [])
        let s = RelayDraft.add(RelayDraft.start(lists, published: published), url: "wss://nos.lol", jobs: [.read, .write])
        XCTAssertEqual(s.layout.last?.section, .yours)
        XCTAssertNotNil(RelayDraft.plan(s, ownRelays: [], ownInbox: "").relayListTags)
    }

    func testPastedWebLinkIsNotARelay() {
        XCTAssertNil(RelayMatrix.relayURL(from: "https://relay.example.com"))
    }
}
