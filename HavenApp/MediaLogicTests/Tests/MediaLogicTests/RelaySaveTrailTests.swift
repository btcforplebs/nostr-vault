import XCTest
@testable import MediaLogic

/// meshign#33: "Relay list not saved: it changed in another app" when nothing
/// had. The page's own last Save wasn't signed, or wasn't on the relays yet.
final class RelaySaveTrailTests: XCTestCase {
    private typealias L = RelaysPageLogic
    private let none = RelayDraft.Published(relayListKnown: true, dmListKnown: true)
    private let jobs: Set<RelayMatrix.Job> = [.read, .write, .dms]

    /// A page opened on `opened`, one Save handed to the signer, then a second edit ready to save.
    private func secondSave(opened: RelayDraft.Published)
        -> (trail: RelaySaveTrail, page: RelayDraft.Published, plan: RelayDraft.Plan, save: UUID) {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        var s = RelayDraft.add(RelayDraft.start(lists, published: opened), url: "wss://relay.damus.io", jobs: jobs)
        let first = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        var trail = RelaySaveTrail()
        let c = trail.checks(opened: s.published, fresh: opened, plan: first)
        XCTAssertEqual(c.relayList, .ok, "the first Save goes out")
        XCTAssertEqual(c.dmInbox, .ok)
        let save = trail.began(first, opened: s.published)
        s = RelayDraft.add(RelayDraft.saved(s, plan: first), url: "wss://relay.primal.net", jobs: jobs)
        return (trail, s.published, RelayDraft.plan(s, ownRelays: [], ownInbox: ""), save)
    }

    private func sign(_ trail: inout RelaySaveTrail, _ save: UUID, at: Int64?) {
        trail.settled(.relayList, signedAt: at, of: save)
        trail.settled(.dmInbox, signedAt: at, of: save)
    }

    private func list(_ url: String, at: Int64) -> RelayDraft.Published {
        RelayDraft.Published(read: [url], write: [url], dms: [url], relayListKnown: true, dmListKnown: true,
                             relayListAt: at, dmListAt: at)
    }

    /// A Vault switch signed while the page was open: Save would drop it.
    func testAVaultSwitchOnThisDeviceStopsTheSave() {
        let opened = list("wss://nostr.wine", at: 100)
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        let s = RelayDraft.add(RelayDraft.start(lists, published: opened), url: "wss://relay.damus.io", jobs: jobs)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        var fresh = opened
        fresh.vaultRelays = [["r", "wss://vault.example"]]
        fresh.relayListAt = 200
        fresh.relayListSignedHere = true
        let c = RelaySaveTrail().checks(opened: s.published, fresh: fresh, plan: plan)
        XCTAssertEqual(c.relayList, .changedHere)
        XCTAssertEqual(c.dmInbox, .ok)
        XCTAssertFalse(RelaySaveTrail.worthAnotherLook(c))
        let words = L.refusal(relayList: c.relayList, dmInbox: c.dmInbox) ?? ""
        XCTAssertTrue(words.contains("not saved: it was changed on this device"), words)
        XCTAssertTrue(words.contains("Your edits are still on this page"), words)
        XCTAssertFalse(words.contains("another app"), words)
    }

    /// Our own last Save counts as published before the relays send it back.
    func testASaveOnTopOfOurOwnUnsentOneGoesOut() {
        var (trail, page, plan, save) = secondSave(opened: none)
        sign(&trail, save, at: 200)
        var fresh = page
        fresh.relayListAt = 200; fresh.dmListAt = 200
        fresh.relayListSignedHere = true; fresh.dmListSignedHere = true
        let c = trail.checks(opened: page, fresh: fresh, plan: plan)
        XCTAssertEqual(c.relayList, .ok)
        XCTAssertEqual(c.dmInbox, .ok)
    }

    func testASaveWhileTheLastIsAtTheSignerSaysSoAtOnce() {
        var (trail, _, plan, save) = secondSave(opened: none)
        XCTAssertEqual(trail.atSigner(plan)?.relayList, .signing)
        trail.settled(.dmInbox, signedAt: 200, of: save)
        XCTAssertEqual(trail.atSigner(plan)?.relayList, .signing)
        XCTAssertEqual(trail.atSigner(plan)?.dmInbox, .ok)
        trail.settled(.relayList, signedAt: 200, of: save)
        XCTAssertNil(trail.atSigner(plan))
        XCTAssertNil(RelaySaveTrail().atSigner(plan))
    }

    /// The false alarm itself: nobody published anything, the relays answer
    /// exactly as before, and `saveCheck` alone says "changed".
    func testASaveStillAtTheSignerIsNotAnotherAppsChange() {
        let (trail, page, plan, _) = secondSave(opened: none)
        XCTAssertEqual(L.checks(opened: page, fresh: none, plan: plan).relayList, .changed, "the bug's cause")
        let c = trail.checks(opened: page, fresh: none, plan: plan)
        XCTAssertEqual(c.relayList, .signing)
        XCTAssertEqual(c.dmInbox, .signing)
        let words = L.refusal(relayList: c.relayList, dmInbox: c.dmInbox) ?? ""
        XCTAssertFalse(words.contains("another app"), words)
        XCTAssertFalse(words.contains("open it again"), words)
        XCTAssertFalse(RelaySaveTrail.worthAnotherLook(c), "a signer can take minutes")
    }

    func testASignedSaveTheRelaysDontHaveYetIsLookedUpAgain() {
        for before in [none, list("wss://nostr.wine", at: 100)] {
            var (trail, page, plan, save) = secondSave(opened: before)
            sign(&trail, save, at: 200)
            let c = trail.checks(opened: page, fresh: before, plan: plan)
            XCTAssertEqual(c.relayList, .lagging)
            XCTAssertEqual(c.dmInbox, .lagging)
            XCTAssertTrue(RelaySaveTrail.worthAnotherLook(c))
            let words = L.refusal(relayList: c.relayList, dmInbox: c.dmInbox) ?? ""
            XCTAssertTrue(words.contains("hasn't reached your relays yet"), "lag never publishes")
            XCTAssertTrue(words.contains("Close Relays and open it again"), "a list that never lands: the way out")
            // The relays catch up: it goes out.
            var landed = page
            landed.relayListAt = 200
            landed.dmListAt = 200
            let after = trail.checks(opened: page, fresh: landed, plan: plan)
            XCTAssertEqual(after.relayList, .ok)
            XCTAssertEqual(after.dmInbox, .ok)
        }
    }

    /// The signer refused: the old list is still the published one.
    func testARefusedSaveComparesWithTheListReallyOutThere() {
        let old = list("wss://nostr.wine", at: 100)
        var (trail, page, plan, save) = secondSave(opened: old)
        sign(&trail, save, at: nil)
        XCTAssertEqual(trail.checks(opened: page, fresh: old, plan: plan).relayList, .ok)
        XCTAssertEqual(trail.checks(opened: page, fresh: old, plan: plan).dmInbox, .ok)
        XCTAssertEqual(trail.checks(opened: page, fresh: list("wss://nostr.land", at: 150), plan: plan).relayList, .changed)
        // Refused twice: still the old list, not the first refused one.
        let again = trail.began(plan, opened: page)
        sign(&trail, again, at: nil)
        XCTAssertEqual(trail.checks(opened: page, fresh: old, plan: plan).relayList, .ok)
    }

    // MARK: - Another account on the same page (Tron, #4021)

    /// Account A's Save was refused by its signer, then the page moved to B.
    func testAnotherAccountNeverInheritsARefusedSave() {
        let aList = list("wss://nostr.wine", at: 100), bList = list("wss://nostr.land", at: 120)
        var (trail, _, _, save) = secondSave(opened: aList)
        sign(&trail, save, at: nil)
        trail.switchedAccount()
        let plan = secondSave(opened: bList).plan
        // Nothing changed for B: no false alarm.
        let same = trail.checks(opened: bList, fresh: bList, plan: plan)
        XCTAssertEqual(same.relayList, .ok)
        XCTAssertEqual(same.dmInbox, .ok)
        // Another app set B's list to what A's was: a real change, not to be overwritten.
        let theirs = trail.checks(opened: bList, fresh: list("wss://nostr.wine", at: 300), plan: plan)
        XCTAssertEqual(theirs.relayList, .changed)
        XCTAssertEqual(theirs.dmInbox, .changed)
    }

    /// A's signer answers after the page moved to B, while B's own Save waits.
    func testALateAnswerNeverLandsInAnotherAccount() {
        let bList = list("wss://nostr.land", at: 120)
        for late in [Int64?.none, 500] {
            var (trail, _, _, aSave) = secondSave(opened: list("wss://nostr.wine", at: 100))
            trail.switchedAccount()
            let (_, page, plan, _) = secondSave(opened: bList)
            let bSave = trail.began(plan, opened: bList)
            sign(&trail, aSave, at: late)
            XCTAssertEqual(trail.checks(opened: page, fresh: bList, plan: plan).relayList, .signing, "B still waits for its own")
            XCTAssertEqual(trail.checks(opened: page, fresh: bList, plan: plan).dmInbox, .signing)
            // B's is signed at 200; another app's change at 300 is newer than B's, older than A's.
            sign(&trail, bSave, at: 200)
            XCTAssertEqual(trail.checks(opened: page, fresh: list("wss://nos.lol", at: 300), plan: plan).relayList, .changed)
        }
    }

    /// A to B and back to A: the first A page's answer isn't the second's.
    func testBackOnTheSameAccountTheOldAnswerIsStillIgnored() {
        let aList = list("wss://nostr.wine", at: 100)
        for late in [Int64?.none, 500] {
            var (trail, page, plan, first) = secondSave(opened: aList)
            trail.switchedAccount()
            trail.switchedAccount()
            XCTAssertEqual(trail.checks(opened: aList, fresh: aList, plan: plan).relayList, .ok, "a fresh page")
            let second = trail.began(plan, opened: aList)
            sign(&trail, first, at: late)
            XCTAssertEqual(trail.checks(opened: page, fresh: aList, plan: plan).relayList, .signing)
            XCTAssertEqual(trail.checks(opened: page, fresh: aList, plan: plan).dmInbox, .signing)
            sign(&trail, second, at: 200)
            XCTAssertEqual(trail.checks(opened: page, fresh: list("wss://nos.lol", at: 300), plan: plan).relayList, .changed)
        }
    }

    // MARK: - The guard is as strict as before

    func testARealChangeIsStillRefused() {
        let theirs = list("wss://nostr.land", at: 300)
        // On the first Save.
        let (_, _, plan, _) = secondSave(opened: none)
        XCTAssertEqual(RelaySaveTrail().checks(opened: none, fresh: theirs, plan: plan).relayList, .changed)
        // After our own Save, newer than it or in the same second.
        for at in [Int64(200), 300] {
            var (trail, page, next, save) = secondSave(opened: none)
            sign(&trail, save, at: at)
            let c = trail.checks(opened: page, fresh: theirs, plan: next)
            XCTAssertEqual(c.relayList, .changed)
            XCTAssertEqual(c.dmInbox, .changed)
            XCTAssertFalse(RelaySaveTrail.worthAnotherLook(c))
        }
    }

    func testAnUnansweredLookupIsStillUnknown() {
        var (trail, page, plan, save) = secondSave(opened: none)
        for signedAt in [Int64?.none, 200] {
            sign(&trail, save, at: signedAt)
            let c = trail.checks(opened: page, fresh: RelayDraft.Published(), plan: plan)
            XCTAssertEqual(c.relayList, .unknown)
            XCTAssertEqual(c.dmInbox, .unknown)
            XCTAssertFalse(RelaySaveTrail.worthAnotherLook(c))
        }
    }

    /// Whatever the trail holds, a Save the plain check refuses never goes
    /// out, except against the list from before a Save the signer refused.
    func testNothingRefusedBeforeGoesOutNow() {
        let old = list("wss://nostr.wine", at: 100)
        let answers = [none, old, list("wss://nostr.land", at: 150), list("wss://nostr.land", at: 300), RelayDraft.Published()]
        for opened in [none, old] {
            for signedAt in [Int64?.none, 200] {
                var (trail, page, plan, save) = secondSave(opened: opened)
                for step in 0..<2 {
                    if step == 1 { sign(&trail, save, at: signedAt) }
                    for fresh in answers where !(step == 1 && signedAt == nil && fresh == opened) {
                        let plain = L.checks(opened: page, fresh: fresh, plan: plan)
                        let c = trail.checks(opened: page, fresh: fresh, plan: plan)
                        if plain.relayList != .ok { XCTAssertNotEqual(c.relayList, .ok) }
                        if plain.dmInbox != .ok { XCTAssertNotEqual(c.dmInbox, .ok) }
                    }
                }
            }
        }
    }
}
