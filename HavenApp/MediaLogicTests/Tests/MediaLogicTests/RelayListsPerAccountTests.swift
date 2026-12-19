import XCTest
@testable import MediaLogic

/// #3939: each account on the device has its own relay lists. The owner's
/// are the fields the config always had; switching accounts never reads,
/// edits or stamps the owner's lists, and a one-account device sees no change.
final class RelayListsPerAccountTests: XCTestCase {
    private let owner = Bech32.encode(hrp: "npub", data: Data(repeating: 1, count: 32))!
    private let second = Bech32.encode(hrp: "npub", data: Data(repeating: 2, count: 32))!
    private var secondHex: String { String(repeating: "02", count: 32) }

    private let ownerRead = ["wss://owner-read.example"]
    private let ownerWrite = ["wss://owner-write.example"]
    private let ownerDMs = ["wss://owner-dm.example"]

    private func config(activeSecond: Bool) -> HavenConfig {
        var c = HavenConfig()
        c.ownerNpub = owner
        c.whitelistedNpubs = [second]
        c.feedRelays = ownerRead
        c.blastrRelays = ownerWrite
        c.dmRelays = ownerDMs
        c.relayListUpdatedAt = 100
        c.dmRelaysUpdatedAt = 100
        c.activeAccountNpub = activeSecond ? second : ""
        return c
    }

    // MARK: Owner: no change

    func testOwnerReadsTheFieldsItAlwaysHad() {
        let c = config(activeSecond: false)
        XCTAssertNil(c.otherActiveRelayAccount)
        XCTAssertEqual(c.readRelays, c.activeFeedRelays)
        XCTAssertEqual(c.writeRelays, c.activeBlastrRelays)
        XCTAssertEqual(c.relayLists(for: owner).read, ownerRead)
        XCTAssertEqual(c.relayLists(for: owner).relayListUpdatedAt, 100)
    }

    /// A config saved by an older build (no per-account key) loads with the
    /// owner's lists as they were and no other entries: no migration.
    func testOldConfigLoadsUnchanged() throws {
        let old = config(activeSecond: false)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        json.removeValue(forKey: "relayListsPerAccount")
        let loaded = try JSONDecoder().decode(HavenConfig.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(loaded.feedRelays, ownerRead)
        XCTAssertEqual(loaded.blastrRelays, ownerWrite)
        XCTAssertEqual(loaded.dmRelays, ownerDMs)
        XCTAssertEqual(loaded.relayListUpdatedAt, 100)
        XCTAssertEqual(loaded.relayListsPerAccount, [:])
    }

    func testEntriesSurviveSaveAndLoad() throws {
        var c = config(activeSecond: true)
        c.setRelayLists(AccountRelayLists(read: ["wss://b.example"], write: ["wss://b.example"], dms: ["wss://bdm.example"],
                                          relayListUpdatedAt: 7, dmRelaysUpdatedAt: 8), for: second)
        let loaded = try JSONDecoder().decode(HavenConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(loaded.relayLists(for: second), c.relayLists(for: second))
        XCTAssertEqual(loaded.relayListsPerAccount.keys.sorted(), [secondHex])
    }

    // MARK: Account switch

    /// The bug: on the second account every reader used the owner's lists.
    func testSwitchingAccountsSwitchesTheListsEveryReaderUses() {
        var c = config(activeSecond: true)
        XCTAssertEqual(c.otherActiveRelayAccount, secondHex)
        // No list known yet: the starter relays, never the owner's.
        XCTAssertEqual(c.readRelays, HavenConfig.fallbackRelays)
        XCTAssertEqual(c.writeRelays, HavenConfig.fallbackWriteRelays)
        XCTAssertEqual(c.dmInboxRelays(for: secondHex), HavenConfig.starterRelays)
        XCTAssertEqual(c.dmInboxRelays(for: secondHex, cached: ["wss://seen.example"]), ["wss://seen.example"])
        XCTAssertFalse(Set(c.readRelays + c.writeRelays).contains(ownerRead[0]))

        c.setRelayLists(AccountRelayLists(read: ["wss://b-read.example"], write: ["wss://b-write.example"],
                                          dms: ["wss://b-dm.example"]), for: second)
        XCTAssertEqual(c.readRelays, ["wss://b-read.example"])
        XCTAssertEqual(c.writeRelays, ["wss://b-write.example"])
        XCTAssertEqual(c.dmInboxRelays(for: secondHex), ["wss://b-dm.example"])
        // The owner's are untouched, and back when switching back.
        XCTAssertEqual(c.feedRelays, ownerRead)
        XCTAssertEqual(c.dmRelays, ownerDMs)
        c.activeAccountNpub = ""
        XCTAssertEqual(c.readRelays, ownerRead)
        XCTAssertEqual(c.writeRelays, ownerWrite)
    }

    /// The local relay is the owner's vault: its broadcast list stays the
    /// owner's whichever account is shown.
    func testVaultListsStayTheOwnersOnAnotherAccount() {
        var c = config(activeSecond: true)
        c.setRelayLists(AccountRelayLists(read: ["wss://b-read.example"], write: ["wss://b-write.example"]), for: second)
        XCTAssertEqual(c.activeBlastrRelays, ownerWrite)
        XCTAssertEqual(c.vaultSeedRelays.sorted(), (ownerRead + ownerWrite).sorted())
    }

    func testOwnerKeyMatchesWhetherNpubOrHex() {
        let c = config(activeSecond: false)
        XCTAssertTrue(c.isOwnerRelayAccount(owner))
        XCTAssertTrue(c.isOwnerRelayAccount(String(repeating: "01", count: 32).uppercased()))
        XCTAssertFalse(c.isOwnerRelayAccount(second))
        XCTAssertEqual(HavenConfig.relayAccountKey(second), secondHex)
    }

    // MARK: Signing as the account (Tron M1 #3942)

    /// What Settings > Relays signs as must be an npub: a hex key never
    /// signs, and every Save on a second account said "not signed".
    func testThePageSignsAsTheActiveAccountsNpub() {
        var c = config(activeSecond: true)
        XCTAssertEqual(c.activeRelayAccount, second)
        XCTAssertEqual(Bech32.decode(c.activeRelayAccount)?.hexString.lowercased(), secondHex)
        XCTAssertEqual(c.relayLists(for: c.activeRelayAccount), c.relayLists(for: secondHex))
        c.activeAccountNpub = ""
        XCTAssertEqual(c.activeRelayAccount, owner)
        c.activeAccountNpub = owner
        XCTAssertEqual(c.activeRelayAccount, owner)
    }

    func testAHexKeyBecomesTheNpubSigningTakes() {
        XCTAssertEqual(HavenConfig.relayAccountNpub(secondHex), second)
        XCTAssertEqual(HavenConfig.relayAccountNpub(secondHex.uppercased()), second)
        XCTAssertEqual(HavenConfig.relayAccountNpub(" \(second) "), second)
        XCTAssertEqual(HavenConfig.relayAccountNpub("abc"), "")
        XCTAssertEqual(HavenConfig.relayAccountNpub(String(repeating: "zz", count: 32)), "")
    }

    // MARK: Sending (Tron M2 #3942)

    /// A second account's post never goes to the owner's write relays,
    /// whichever account is shown: that tied the two identities together.
    func testASecondAccountsPostNeverGoesToTheOwnersWriteRelays() {
        for showingSecond in [true, false] {
            var c = config(activeSecond: showingSecond)
            c.setRelayLists(AccountRelayLists(read: ["wss://b-read.example"], write: ["wss://b-write.example"]), for: second)
            let direct = RelayConfiguration.directBroadcastRelays(
                kind: 1, tags: [], blastrRelays: RelayConfiguration.blastrRelays(config: c, mesh: nil, author: secondHex))
            XCTAssertEqual(direct, ["wss://b-write.example"])
            XCTAssertEqual(c.writeRelays(forAuthor: secondHex), ["wss://b-write.example"])
            XCTAssertFalse(Set(direct + c.writeRelays(forAuthor: secondHex)).contains(ownerWrite[0]))
            // No list of its own yet: the starter relays, still not the owner's.
            c.relayListsPerAccount = [:]
            XCTAssertEqual(c.writeRelays(forAuthor: secondHex), HavenConfig.fallbackWriteRelays)
            XCTAssertFalse(RelayConfiguration.blastrRelays(config: c, mesh: nil, author: secondHex).contains(ownerWrite[0]))
        }
    }

    /// The owner's Desktop Vault would send a plain write on to the owner's
    /// list (Tron M4): on a second account's send list it is marked
    /// `?pulled=1` (kept, not sent); reads and the owner's list keep it plain.
    func testASecondAccountsPostReachesTheDesktopVaultOnlyAsPulled() {
        for showingSecond in [true, false] {
            var c = config(activeSecond: showingSecond)
            c.desktopVaults = [DesktopVault(id: "https:owner-vault.example", name: "Mac", httpsURL: "https://owner-vault.example", order: 0)]
            c.setRelayLists(AccountRelayLists(read: ["wss://b-read.example"], write: ["wss://b-write.example"]), for: second)
            let plain = c.desktopVaultWssURLs
            XCTAssertFalse(plain.isEmpty, "the Vault is in effect")
            let pulled = plain.map { PulledInjection.url($0)!.absoluteString }
            for list in [RelayConfiguration.blastrRelays(config: c, mesh: nil, author: secondHex),
                         c.writeRelays(forAuthor: secondHex), c.blastrRelays(forAccount: second)] {
                XCTAssertTrue(Set(list).isDisjoint(with: plain), "no plain Vault URL: \(list)")
                XCTAssertFalse(list.contains(ownerWrite[0]))
                XCTAssertEqual(Array(list.prefix(pulled.count)), pulled)
                XCTAssertTrue(list.contains("wss://b-write.example"))
            }
            // Listed in the account's own write list too: still only pulled.
            c.setRelayLists(AccountRelayLists(write: ["wss://owner-vault.example/", "wss://b-write.example"]), for: second)
            XCTAssertEqual(c.blastrRelays(forAccount: second), pulled + ["wss://b-write.example"])
            // The owner's send list and every read list keep the plain Vault.
            let ownerHex = String(repeating: "01", count: 32)
            XCTAssertTrue(Set(c.writeRelays(forAuthor: ownerHex)).isSuperset(of: plain))
            XCTAssertTrue(Set(c.feedRelays(forAccount: second)).isSuperset(of: plain))
        }
    }

    /// The owner's events go where they always went, on either account.
    func testTheOwnersPostKeepsTheOwnersBroadcastList() {
        for showingSecond in [true, false] {
            var c = config(activeSecond: showingSecond)
            c.setRelayLists(AccountRelayLists(write: ["wss://b-write.example"]), for: second)
            let ownerHex = String(repeating: "01", count: 32)
            XCTAssertEqual(RelayConfiguration.blastrRelays(config: c, mesh: nil, author: ownerHex),
                           RelayConfiguration.blastrRelays(config: c, mesh: nil))
            XCTAssertEqual(c.writeRelays(forAuthor: ownerHex), ownerWrite)
        }
    }

    /// Someone else's event (a rebroadcast) goes out on the active account's
    /// list, as every send did before.
    func testSomeoneElsesEventUsesTheActiveAccount() {
        var c = config(activeSecond: true)
        c.setRelayLists(AccountRelayLists(write: ["wss://b-write.example"]), for: second)
        let stranger = String(repeating: "09", count: 32)
        XCTAssertEqual(c.writeRelays(forAuthor: stranger), ["wss://b-write.example"])
        XCTAssertEqual(c.writeRelays(forAuthor: ""), c.writeRelays)
        c.activeAccountNpub = ""
        XCTAssertEqual(c.writeRelays(forAuthor: stranger), ownerWrite)
    }

    // MARK: This device's relay and the vault (Tron M3 #3942)

    /// The local relay and the vault send on the owner's list, so only the
    /// owner's side may go through them; another account's note is stored
    /// through `?pulled=1` and never blasted.
    func testOnlyTheOwnersSideIsBlastedByTheRelayOrTheVault() {
        let ownerHex = String(repeating: "01", count: 32)
        let stranger = String(repeating: "09", count: 32)
        var c = config(activeSecond: true)
        XCTAssertTrue(c.ownRelayBlasts(author: ownerHex))
        XCTAssertFalse(c.ownRelayBlasts(author: secondHex))
        XCTAssertFalse(c.ownRelayBlasts(author: stranger), "a rebroadcast on the second account goes out on its list")
        c.activeAccountNpub = ""
        XCTAssertTrue(c.ownRelayBlasts(author: ownerHex))
        XCTAssertFalse(c.ownRelayBlasts(author: secondHex), "whichever account is shown")
        XCTAssertTrue(c.ownRelayBlasts(author: stranger))
        // One-account device: every event as before.
        var solo = config(activeSecond: false)
        solo.whitelistedNpubs = []
        XCTAssertTrue(solo.ownRelayBlasts(author: ownerHex))
        XCTAssertTrue(solo.ownRelayBlasts(author: stranger))
    }

    /// postEvent step 1 and the vault hand-off both ask `ownRelayBlasts`;
    /// the other branch writes through `?pulled=1` (keepHandedOffNote).
    func testPostEventTakesThePulledPathForAnotherAccount() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp/Services/Nostr")
        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let broadcast = try read("NostrService+Broadcast.swift")
        XCTAssertTrue(broadcast.contains("if handoff == nil { if ConfigService.shared.config.ownRelayBlasts(author: event.pubkey) "
                                         + "{ writeToOwnRelay(str, eventId: event.id) } else { keepHandedOffNote(eventDict) } }"))
        let handoff = try read("VaultPublishHandoff.swift")
        XCTAssertTrue(handoff.contains("guard VaultHandoffDecision.handsOff(kind: event.kind), "
                                       + "ConfigService.shared.config.ownRelayBlasts(author: event.pubkey),"))
        XCTAssertTrue(handoff.contains("let url = PulledInjection.url(ConfigService.shared.config.nostrURL)"))
    }

    // MARK: Adopting published lists

    func testAnotherAccountsPublishedListGoesToItsOwnEntry() {
        var c = config(activeSecond: true)
        XCTAssertTrue(c.adoptRelayList(read: ["wss://b-read.example"], write: ["wss://b-write.example"],
                                       publishedAt: 50, for: secondHex, now: 1000))
        XCTAssertEqual(c.relayLists(for: second).read, ["wss://b-read.example"])
        XCTAssertEqual(c.relayLists(for: second).relayListUpdatedAt, 50)
        XCTAssertEqual(c.feedRelays, ownerRead, "the owner's lists stay")
        XCTAssertEqual(c.relayListUpdatedAt, 100, "and so does the owner's stamp")
        // An older copy doesn't replace it.
        XCTAssertFalse(c.adoptRelayList(read: ["wss://old.example"], write: ["wss://old.example"],
                                        publishedAt: 40, for: secondHex, now: 1000))
        XCTAssertEqual(c.relayLists(for: second).read, ["wss://b-read.example"])
    }

    func testOwnersPublishedListStillAdoptsAsBefore() {
        var a = config(activeSecond: true)
        var b = config(activeSecond: true)
        a.adoptRelayList(read: ["wss://new.example"], write: ["wss://new.example"], publishedAt: 200, now: 1000)
        b.adoptRelayList(read: ["wss://new.example"], write: ["wss://new.example"], publishedAt: 200, for: owner, now: 1000)
        XCTAssertEqual(a, b)
        XCTAssertEqual(b.feedRelays, ["wss://new.example"])
        XCTAssertEqual(b.relayListsPerAccount, [:])
    }
}
