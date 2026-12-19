import XCTest
@testable import MediaLogic

/// #3939: Settings > Relays saves into the active account's lists, and a list
/// a Save publishes is stamped only once it is signed, so a refused sign
/// can't stop the published list from being adopted again.
final class RelayDraftAccountTests: XCTestCase {
    private let owner = Bech32.encode(hrp: "npub", data: Data(repeating: 1, count: 32))!
    private let second = Bech32.encode(hrp: "npub", data: Data(repeating: 2, count: 32))!
    private func key(_ url: String) -> String { RelayMatrix.key(url) }

    private func baseConfig() -> HavenConfig {
        var c = HavenConfig()
        c.ownerNpub = owner
        c.whitelistedNpubs = [second]
        c.activeAccountNpub = second
        c.feedRelays = ["wss://owner.example"]
        c.blastrRelays = ["wss://owner.example"]
        c.dmRelays = ["wss://owner.example"]
        c.relayListUpdatedAt = 100
        c.dmRelaysUpdatedAt = 100
        return c
    }

    /// The second account's published lists, as the page found them.
    private let published = RelayDraft.Published(read: ["wss://b.example"], write: ["wss://b.example"],
                                                 dms: ["wss://b.example"], relayListKnown: true, dmListKnown: true)

    private func editedState(_ config: HavenConfig) -> RelayDraft.State {
        let mine = config.relayLists(for: second)
        let lists = RelayMatrix.Lists(read: mine.read, write: mine.write, dms: mine.dms, search: [], importing: [])
        var s = RelayDraft.start(lists, published: published)
        s = RelayDraft.add(s, url: "wss://added.example", jobs: [.read, .write, .dms])
        s = RelayDraft.toggle(s, key: key("wss://added.example"), job: .read)
        s = RelayDraft.toggle(s, key: key("wss://added.example"), job: .read)
        return s
    }

    func testSaveOnAnotherAccountWritesItsListsNotTheOwners() {
        var config = baseConfig()
        let s = editedState(config)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        RelayDraft.write(s, plan: plan, into: &config, account: second, now: 500)
        XCTAssertTrue(config.relayLists(for: second).read.contains("wss://b.example"))
        XCTAssertEqual(config.feedRelays, ["wss://owner.example"])
        XCTAssertEqual(config.blastrRelays, ["wss://owner.example"])
        XCTAssertEqual(config.dmRelays, ["wss://owner.example"])
        XCTAssertEqual(config.relayListUpdatedAt, 100)
        XCTAssertEqual(config.dmRelaysUpdatedAt, 100)
    }

    /// The refused-sign case: the Save planned to publish, the signer said
    /// no. Nothing stamped the device copy, so the published list (older
    /// than "now", newer than the last stamp) is still adopted.
    func testRefusedSignLeavesStampsSoPublishedListIsAdoptedAgain() {
        var config = baseConfig()
        config.setRelayLists(AccountRelayLists(read: ["wss://b.example"], write: ["wss://b.example"], dms: ["wss://b.example"],
                                               relayListUpdatedAt: 50, dmRelaysUpdatedAt: 50), for: second)
        var s = RelayDraft.start(RelayMatrix.Lists(read: ["wss://b.example"], write: ["wss://b.example"], dms: ["wss://b.example"],
                                                   search: [], importing: []), published: published)
        s = RelayDraft.add(s, url: "wss://wanted.example", jobs: [.read, .write, .dms])
        s = RelayDraft.toggle(s, key: key("wss://wanted.example"), job: .read)
        s = RelayDraft.toggle(s, key: key("wss://wanted.example"), job: .read)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        // Whether this edit publishes depends on Yours rows; force both.
        let publishing = RelayDraft.Plan(relayListTags: [["r", "wss://b.example"]], relayListChanges: plan.relayListChanges,
                                         dmRelays: ["wss://b.example"], dmChanges: plan.dmChanges, localChanges: plan.localChanges,
                                         relayListHeld: false, dmListHeld: false)
        RelayDraft.write(s, plan: publishing, into: &config, account: second, now: 500)
        let mine = config.relayLists(for: second)
        XCTAssertEqual(mine.relayListUpdatedAt, 50, "not stamped before the signer signs")
        XCTAssertEqual(mine.dmRelaysUpdatedAt, 50)
        // The signer refused: nothing else stamps it. The published copy from
        // time 60 wins at the next launch.
        XCTAssertTrue(HavenConfig.adoptsRelayList(localUpdatedAt: mine.relayListUpdatedAt, publishedAt: 60))
        XCTAssertEqual(HavenConfig.dmInboxSyncAction(local: mine.dms, localUpdatedAt: mine.dmRelaysUpdatedAt,
                                                     published: ["wss://b.example"], publishedAt: 60), .adopt)
        XCTAssertEqual(RelaysPageLogic.notSigned("Relay list"),
                       "Relay list not published: your signer didn't sign it. "
                        + "This device keeps your change until the next launch, when your published list replaces it.")
    }

    /// Without a publish (held, or only device rows) the edit is stamped now,
    /// as before (A5), in the account's own entry.
    func testHeldEditIsStampedNowInItsAccount() {
        var config = baseConfig()
        var s = RelayDraft.start(RelayMatrix.Lists(read: [], write: [], dms: ["wss://b.example"], search: [], importing: []),
                                 published: RelayDraft.Published(dms: ["wss://b.example"], relayListKnown: true, dmListKnown: false))
        s = RelayDraft.toggle(s, key: key("wss://b.example"), job: .dms)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertTrue(plan.dmListHeld)
        RelayDraft.write(s, plan: plan, into: &config, account: second, now: 500)
        XCTAssertEqual(config.relayLists(for: second).dmRelaysUpdatedAt, 500)
        XCTAssertEqual(config.dmRelaysUpdatedAt, 100, "the owner's stamp stays")
    }

    /// The owner's Save: the same fields as before.
    func testOwnerSaveWritesTheTopLevelLists() {
        var config = baseConfig()
        config.activeAccountNpub = ""
        var s = RelayDraft.start(RelayMatrix.Lists(read: ["wss://owner.example"], write: ["wss://owner.example"],
                                                   dms: ["wss://owner.example"], search: [], importing: []),
                                 published: RelayDraft.Published(relayListKnown: true, dmListKnown: true))
        s = RelayDraft.toggle(s, key: key("wss://owner.example"), job: .dms)
        RelayDraft.write(s, into: &config, now: 500)
        XCTAssertEqual(config.dmRelays, [])
        XCTAssertEqual(config.dmRelaysUpdatedAt, 500)
        XCTAssertEqual(config.relayListsPerAccount, [:])
    }

    // MARK: Use your published lists

    func testRepairOfferedOnlyOnAMultiAccountDeviceMissingPublishedRelays() {
        let leaked = AccountRelayLists(read: ["wss://relay.primal.net"], write: ["wss://relay.primal.net"],
                                       dms: ["wss://relay.primal.net", "wss://relay.btcforplebs.com"])
        let theirs = RelayDraft.Published(read: ["wss://relay.primal.net"], write: ["wss://relay.primal.net"],
                                          dms: (1...6).map { "wss://dm\($0).example" }, relayListKnown: true, dmListKnown: true)
        XCTAssertTrue(RelaysPageLogic.offersUsePublished(device: leaked, published: theirs, accounts: 2))
        XCTAssertFalse(RelaysPageLogic.offersUsePublished(device: leaked, published: theirs, accounts: 1),
                       "a one-account device never sees it")
        var unknown = theirs
        unknown.dmListKnown = false
        XCTAssertFalse(RelaysPageLogic.offersUsePublished(device: leaked, published: unknown, accounts: 2))
        let inStep = AccountRelayLists(read: theirs.read, write: theirs.write, dms: theirs.dms + ["wss://extra.example"])
        XCTAssertFalse(RelaysPageLogic.offersUsePublished(device: inStep, published: theirs, accounts: 2))
    }

    func testRepairTakesThePublishedListsAndKeepsDeviceOnlyRelays() {
        let device = AccountRelayLists(read: ["wss://relay.primal.net", "ws://192.168.1.5:3355"], write: ["wss://relay.primal.net"],
                                       dms: ["wss://relay.primal.net"], relayListUpdatedAt: 900, dmRelaysUpdatedAt: 900)
        let theirs = RelayDraft.Published(read: ["wss://a.example"], write: ["wss://a.example"],
                                          dms: ["wss://dm.example"], relayListKnown: true, dmListKnown: true)
        let next = RelaysPageLogic.usingPublished(device, published: theirs)
        XCTAssertEqual(next.read, ["wss://a.example", "ws://192.168.1.5:3355"])
        XCTAssertEqual(next.write, ["wss://a.example"])
        XCTAssertEqual(next.dms, ["wss://dm.example"])
        XCTAssertEqual(next.relayListUpdatedAt, 900)
        XCTAssertFalse(RelaysPageLogic.offersUsePublished(device: next, published: theirs, accounts: 2))
    }
}
