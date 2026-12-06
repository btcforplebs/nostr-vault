import XCTest
@testable import MediaLogic

/// Per-show keys (F4 design §2, Tron review §7: M2, M3, S2, S4, S6, L1).
final class ShowKeyTests: XCTestCase {
    private func key(_ c: Character) -> String { String(repeating: c, count: 64) }
    private lazy var show = key("a")
    private lazy var owner = key("b")
    private lazy var other = key("c")

    // MARK: - L1 allowlist

    func testOnlyShowKindsAreSigned() {
        for kind in [0, 54, 10002, 10063, 10154] {
            XCTAssertNil(ShowKeyRules.refusal(kind: kind, tags: [], show: show, owner: owner, signedIds: [], safe: true), "kind \(kind)")
        }
        for kind in [1, 3, 4, 7, 14, 1059, 1111, 9734, 24242, 30078, 10064, 10164, 7375] {
            XCTAssertNotNil(ShowKeyRules.refusal(kind: kind, tags: [], show: show, owner: owner, signedIds: [], safe: true), "kind \(kind)")
        }
    }

    func testShowKeyEqualToOwnerIsRefused() {
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 54, tags: [], show: owner, owner: owner.uppercased(), signedIds: [], safe: true))
    }

    func testDeletionOnlyOfWhatTheShowSigned() {
        let mine = "e1"
        XCTAssertNil(ShowKeyRules.refusal(kind: 5, tags: [["e", mine], ["k", "54"]], show: show, owner: owner, signedIds: [mine], safe: true))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["e", "someone-else"]], show: show, owner: owner, signedIds: [mine], safe: true))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["e", mine], ["k", "1"]], show: show, owner: owner, signedIds: [mine], safe: true))
        XCTAssertNil(ShowKeyRules.refusal(kind: 5, tags: [["a", "10154:\(show):"]], show: show, owner: owner, signedIds: [], safe: true))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["a", "30078:\(owner):nv-show-key:\(show)"]], show: show, owner: owner, signedIds: [], safe: true))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["a", "10154:\(other):"]], show: show, owner: owner, signedIds: [], safe: true))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [], show: show, owner: owner, signedIds: [], safe: true), "names nothing")
    }

    // MARK: - M2 gate in the signer (Tron must-fix 1 on #3091)

    func testProfileEpisodesAndShowMetadataWaitForASafeKey() {
        for kind in [0, 54, 10154] {
            XCTAssertEqual(ShowKeyRules.refusal(kind: kind, tags: [], show: show, owner: owner, signedIds: [], safe: false),
                           ShowKeyRules.unsafeRefusal, "kind \(kind)")
            XCTAssertNil(ShowKeyRules.refusal(kind: kind, tags: [], show: show, owner: owner, signedIds: [], safe: true))
        }
        // Relay and media server lists aren't the show going out.
        for kind in [10002, 10063] {
            XCTAssertNil(ShowKeyRules.refusal(kind: kind, tags: [], show: show, owner: owner, signedIds: [], safe: false))
        }
        // Not-a-show-kind still wins over the safety reason.
        XCTAssertNotEqual(ShowKeyRules.refusal(kind: 1, tags: [], show: show, owner: owner, signedIds: [], safe: false),
                          ShowKeyRules.unsafeRefusal)
    }

    // MARK: - M2 read-back never from this device (Tron must-fix 2 on #3091)

    func testReadBackLeavesOutThisDeviceByHostAndNpub() {
        typealias V = ShowKeyRules.VaultCandidate
        let vaults = [
            V(name: "This Mac", httpsURL: "https://vault.me.com", meshNpub: "npub1self"),
            V(name: "Same npub", httpsURL: "https://other-name.me.com", meshNpub: "npub1self"),
            V(name: "Studio", httpsURL: "https://studio.me.com/", meshNpub: "npub1studio"),
            V(name: "Mesh only", httpsURL: nil, meshNpub: "npub1mesh"),
            V(name: "", httpsURL: "https://Box.Me.com", meshNpub: nil),
        ]
        let got = ShowKeyRules.readBackVaults(vaults, ownMeshNpub: "npub1self", ownHosts: ["VAULT.me.com/"])
        XCTAssertEqual(got.map(\.name), ["Studio", "box.me.com"])
        XCTAssertEqual(got.first?.base, "wss://studio.me.com/")
        XCTAssertEqual(ShowKeyRules.readBackVaults(vaults, ownMeshNpub: nil, ownHosts: ["wss://vault.me.com"]).map(\.name),
                       ["Same npub", "Studio", "box.me.com"], "host alone still drops this Mac")
    }

    func testMeshOnlyUsersAreSteeredToExport() {
        let s = ShowKeyRules.Safety(canReadBack: false)
        XCTAssertFalse(s.canPublish)
        XCTAssertFalse(s.line.contains("Desktop Vault"))
        XCTAssertTrue(s.line.contains("export"))
    }

    // MARK: - S3 show keys belong to an owner

    func testAnotherAccountCantSeeOrUseTheLastAccountsShowKeys() {
        let kc = FakeKeychain()
        XCTAssertEqual(ShowKeyStore.save(nsec: "nsec1k", show: show, owner: owner, in: kc, privateGroup: nil), .saved)
        XCTAssertEqual(ShowKeyStore.shows(owner: other, in: kc), [])
        XCTAssertNil(ShowKeyStore.nsec(show: show, owner: other, in: kc, privateGroup: nil))
        XCTAssertTrue(ShowKeyStore.delete(show: show, owner: other, afterExport: true, in: kc))
        XCTAssertEqual(ShowKeyStore.shows(owner: owner, in: kc), [show], "another owner's delete can't reach it")
        XCTAssertEqual(ShowKeyStore.nsec(show: show.uppercased(), owner: owner.uppercased(), in: kc, privateGroup: nil), "nsec1k")
        XCTAssertNil(ShowKeyRules.show(fromAccount: show, owner: owner), "a bare show account belongs to no one")
    }

    // MARK: - M3 restore

    func testRestoreVerdicts() {
        let d = ShowKeyRules.backupDTag(show: show)
        XCTAssertEqual(ShowKeyRules.restoreVerdict(eventAuthor: owner, owner: owner, dTag: d, derivedPubkey: show, ownerListShows: [show]), .ok)
        XCTAssertEqual(ShowKeyRules.restoreVerdict(eventAuthor: owner, owner: owner, dTag: d, derivedPubkey: show, ownerListShows: []), .notInList,
                       "a list that lost the show must not throw the key away")
        XCTAssertEqual(ShowKeyRules.restoreVerdict(eventAuthor: owner, owner: owner, dTag: d, derivedPubkey: show, ownerListShows: nil), .notInList)
        if case .refused = ShowKeyRules.restoreVerdict(eventAuthor: other, owner: owner, dTag: d, derivedPubkey: show, ownerListShows: [show]) {} else { XCTFail("author") }
        if case .refused = ShowKeyRules.restoreVerdict(eventAuthor: owner, owner: owner, dTag: d, derivedPubkey: other, ownerListShows: [show]) {} else { XCTFail("d mismatch") }
        if case .refused = ShowKeyRules.restoreVerdict(eventAuthor: owner, owner: owner, dTag: d, derivedPubkey: nil, ownerListShows: [show]) {} else { XCTFail("unreadable") }
        if case .refused = ShowKeyRules.restoreVerdict(eventAuthor: owner, owner: owner, dTag: "nv-wallet", derivedPubkey: show, ownerListShows: [show]) {} else { XCTFail("not a backup") }
    }

    func testRestoreTriesEveryVaultsCopiesNewestFirstOncePerId() {
        typealias E = (id: String, d: String, createdAt: Int64)
        let a = ShowKeyRules.backupDTag(show: show), b = ShowKeyRules.backupDTag(show: other)
        // This device's /private, then a Desktop Vault's: the same backup
        // ("x") comes back from both; "y" is newer but only on the desktop.
        let events: [E] = [("x", a, 100), ("z", b, 50), ("x", a, 100), ("y", a, 200), ("w", a, 10)]
        let groups = ShowKeyRules.newestFirstPerDTag(events) { $0 }
        XCTAssertEqual(groups.map { $0.map(\.id) }, [["y", "x", "w"], ["z"]])
        XCTAssertTrue(ShowKeyRules.newestFirstPerDTag([E]()) { $0 }.isEmpty)
    }

    func testRestoreSummary() {
        XCTAssertEqual(ShowKeyRules.restoreSummary([]), "No show keys were found in your Vaults.")
        XCTAssertEqual(ShowKeyRules.restoreSummary([.ok]), "1 show key is on this device.")
        XCTAssertEqual(ShowKeyRules.restoreSummary([.ok, .notInList, .refused("x")]),
                       "2 show keys are on this device. 1 isn't on your list of shows; edit the show and save to add it back. 1 couldn't be used and was left alone.")
    }

    func testBackupDTagRoundTrips() {
        XCTAssertEqual(ShowKeyRules.show(fromDTag: ShowKeyRules.backupDTag(show: show.uppercased())), show)
        XCTAssertNil(ShowKeyRules.show(fromDTag: "nv-show-key:nothex"))
    }

    // MARK: - M2 before the first publish

    func testShowNeedsACopyOffThisDeviceBeforePublishing() {
        var s = ShowKeyRules.Safety()
        XCTAssertFalse(s.canPublish)
        XCTAssertTrue(s.line.contains("only on this device"))
        s.exported = true
        XCTAssertTrue(s.canPublish)
        s = ShowKeyRules.Safety(readBackFrom: ["Studio Mac"])
        XCTAssertTrue(s.canPublish)
        XCTAssertTrue(s.line.contains("Studio Mac"))
    }

    // MARK: - S4 theft alarm

    func testEventsNoDeviceSignedAreSuspects() {
        let seen: [ShowTheftAlarm.Seen] = [
            .init(id: "mine", pubkey: show, kind: 54, createdAt: 200),
            .init(id: "THIEF", pubkey: show, kind: 0, createdAt: 300),
            .init(id: "old", pubkey: show, kind: 54, createdAt: 50),
            .init(id: "del", pubkey: show, kind: 5, createdAt: 300),
            .init(id: "x", pubkey: other, kind: 54, createdAt: 300),
        ]
        let s = ShowTheftAlarm.suspects(seen, show: show, signed: ["mine"], since: 100)
        XCTAssertEqual(s.map(\.id), ["THIEF"])
    }

    func testPublishLogMergesAndCaps() {
        var a = ShowPublishLog(), b = ShowPublishLog()
        a.add("1"); a.add("2"); b.add("2"); b.add("3")
        a.merge(b)
        XCTAssertEqual(a.ids, ["1", "2", "3"])
        for i in 0..<(ShowPublishLog.cap + 5) { a.add("n\(i)") }
        XCTAssertEqual(a.ids.count, ShowPublishLog.cap)
        XCTAssertEqual(a.ids.last, "n\(ShowPublishLog.cap + 4)")
    }

    // MARK: - S2 / S6 keychain

    func testKeyGoesInThePrivateGroupThisDeviceOnlyAndIsNeverOverwritten() {
        let kc = FakeKeychain()
        let group = "525WQ48Y72.com.havenapp.relay"
        XCTAssertEqual(ShowKeyStore.save(nsec: "nsec1first", show: show, owner: owner, in: kc, privateGroup: group), .saved)
        XCTAssertEqual(kc.rows.first?.service, ShowKeyRules.keychainService)
        XCTAssertEqual(kc.rows.first?.group, group)
        XCTAssertEqual(kc.rows.first?.accessible, CredentialStore.accessible)
        XCTAssertEqual(ShowKeyStore.save(nsec: "nsec1first", show: show, owner: owner, in: kc, privateGroup: group), .alreadyHeld)
        XCTAssertEqual(ShowKeyStore.save(nsec: "nsec1other", show: show, owner: owner, in: kc, privateGroup: group), .conflict)
        XCTAssertEqual(ShowKeyStore.nsec(show: show, owner: owner, in: kc, privateGroup: group), "nsec1first")
        XCTAssertEqual(ShowKeyStore.shows(owner: owner, in: kc), [show])
    }

    func testOnlyAnExportUnlocksDeletion() {
        let kc = FakeKeychain()
        _ = ShowKeyStore.save(nsec: "nsec1k", show: show, owner: owner, in: kc, privateGroup: nil)
        XCTAssertFalse(ShowKeyStore.delete(show: show, owner: owner, afterExport: false, in: kc))
        XCTAssertEqual(ShowKeyStore.shows(owner: owner, in: kc), [show])
        // Factory reset's wipe of the password service leaves show keys.
        CredentialStore.deleteAll(in: kc)
        XCTAssertEqual(ShowKeyStore.shows(owner: owner, in: kc), [show])
        XCTAssertTrue(ShowKeyStore.delete(show: show, owner: owner, afterExport: true, in: kc))
        XCTAssertEqual(ShowKeyStore.shows(owner: owner, in: kc), [])
    }

    func testMigrationMovesShowKeysIntoThePrivateGroup() {
        let kc = FakeKeychain()
        kc.put(ShowKeyRules.keychainAccount(owner: owner, show: show), "nsec1k", group: kc.defaultGroup, accessible: kSecAttrAccessibleAfterFirstUnlock as String,
               service: ShowKeyRules.keychainService)
        XCTAssertTrue(CredentialStore.migratedServices.contains(ShowKeyRules.keychainService))
        CredentialStore.migrateToThisDeviceOnly(in: kc, privateGroup: "525WQ48Y72.com.havenapp.relay")
        XCTAssertEqual(kc.rows.map(\.group), ["525WQ48Y72.com.havenapp.relay"])
        XCTAssertEqual(kc.rows.map(\.accessible), [CredentialStore.accessible])
    }
}
