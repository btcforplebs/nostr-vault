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
            XCTAssertNil(ShowKeyRules.refusal(kind: kind, tags: [], show: show, owner: owner, signedIds: []), "kind \(kind)")
        }
        for kind in [1, 3, 4, 7, 14, 1059, 1111, 9734, 24242, 30078, 10064, 10164, 7375] {
            XCTAssertNotNil(ShowKeyRules.refusal(kind: kind, tags: [], show: show, owner: owner, signedIds: []), "kind \(kind)")
        }
    }

    func testShowKeyEqualToOwnerIsRefused() {
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 54, tags: [], show: owner, owner: owner.uppercased(), signedIds: []))
    }

    func testDeletionOnlyOfWhatTheShowSigned() {
        let mine = "e1"
        XCTAssertNil(ShowKeyRules.refusal(kind: 5, tags: [["e", mine], ["k", "54"]], show: show, owner: owner, signedIds: [mine]))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["e", "someone-else"]], show: show, owner: owner, signedIds: [mine]))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["e", mine], ["k", "1"]], show: show, owner: owner, signedIds: [mine]))
        XCTAssertNil(ShowKeyRules.refusal(kind: 5, tags: [["a", "10154:\(show):"]], show: show, owner: owner, signedIds: []))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["a", "30078:\(owner):nv-show-key:\(show)"]], show: show, owner: owner, signedIds: []))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [["a", "10154:\(other):"]], show: show, owner: owner, signedIds: []))
        XCTAssertNotNil(ShowKeyRules.refusal(kind: 5, tags: [], show: show, owner: owner, signedIds: []), "names nothing")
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
        XCTAssertEqual(ShowKeyStore.save(nsec: "nsec1first", show: show, in: kc, privateGroup: group), .saved)
        XCTAssertEqual(kc.rows.first?.service, ShowKeyRules.keychainService)
        XCTAssertEqual(kc.rows.first?.group, group)
        XCTAssertEqual(kc.rows.first?.accessible, CredentialStore.accessible)
        XCTAssertEqual(ShowKeyStore.save(nsec: "nsec1first", show: show, in: kc, privateGroup: group), .alreadyHeld)
        XCTAssertEqual(ShowKeyStore.save(nsec: "nsec1other", show: show, in: kc, privateGroup: group), .conflict)
        XCTAssertEqual(ShowKeyStore.nsec(show: show, in: kc, privateGroup: group), "nsec1first")
        XCTAssertEqual(ShowKeyStore.shows(in: kc), [show])
    }

    func testOnlyAnExportUnlocksDeletion() {
        let kc = FakeKeychain()
        _ = ShowKeyStore.save(nsec: "nsec1k", show: show, in: kc, privateGroup: nil)
        XCTAssertFalse(ShowKeyStore.delete(show: show, afterExport: false, in: kc))
        XCTAssertEqual(ShowKeyStore.shows(in: kc), [show])
        // Factory reset's wipe of the password service leaves show keys.
        CredentialStore.deleteAll(in: kc)
        XCTAssertEqual(ShowKeyStore.shows(in: kc), [show])
        XCTAssertTrue(ShowKeyStore.delete(show: show, afterExport: true, in: kc))
        XCTAssertEqual(ShowKeyStore.shows(in: kc), [])
    }

    func testMigrationMovesShowKeysIntoThePrivateGroup() {
        let kc = FakeKeychain()
        kc.put(show, "nsec1k", group: kc.defaultGroup, accessible: kSecAttrAccessibleAfterFirstUnlock as String,
               service: ShowKeyRules.keychainService)
        XCTAssertTrue(CredentialStore.migratedServices.contains(ShowKeyRules.keychainService))
        CredentialStore.migrateToThisDeviceOnly(in: kc, privateGroup: "525WQ48Y72.com.havenapp.relay")
        XCTAssertEqual(kc.rows.map(\.group), ["525WQ48Y72.com.havenapp.relay"])
        XCTAssertEqual(kc.rows.map(\.accessible), [CredentialStore.accessible])
    }
}
