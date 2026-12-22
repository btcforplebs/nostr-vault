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
        -> (trail: RelaySaveTrail, page: RelayDraft.Published, plan: RelayDraft.Plan) {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        var s = RelayDraft.add(RelayDraft.start(lists, published: opened), url: "wss://relay.damus.io", jobs: jobs)
        let first = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        var trail = RelaySaveTrail()
        let c = trail.checks(opened: s.published, fresh: opened, plan: first)
        XCTAssertEqual(c.relayList, .ok, "the first Save goes out")
        XCTAssertEqual(c.dmInbox, .ok)
        trail.began(first, opened: s.published)
        s = RelayDraft.add(RelayDraft.saved(s, plan: first), url: "wss://relay.primal.net", jobs: jobs)
        return (trail, s.published, RelayDraft.plan(s, ownRelays: [], ownInbox: ""))
    }

    private func sign(_ trail: inout RelaySaveTrail, at: Int64?) {
        trail.settled(.relayList, signedAt: at)
        trail.settled(.dmInbox, signedAt: at)
    }

    private func list(_ url: String, at: Int64) -> RelayDraft.Published {
        RelayDraft.Published(read: [url], write: [url], dms: [url], relayListKnown: true, dmListKnown: true,
                             relayListAt: at, dmListAt: at)
    }

    /// The false alarm itself: nobody published anything, the relays answer
    /// exactly as before, and `saveCheck` alone says "changed".
    func testASaveStillAtTheSignerIsNotAnotherAppsChange() {
        let (trail, page, plan) = secondSave(opened: none)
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
            var (trail, page, plan) = secondSave(opened: before)
            sign(&trail, at: 200)
            let c = trail.checks(opened: page, fresh: before, plan: plan)
            XCTAssertEqual(c.relayList, .lagging)
            XCTAssertEqual(c.dmInbox, .lagging)
            XCTAssertTrue(RelaySaveTrail.worthAnotherLook(c))
            XCTAssertNotNil(L.refusal(relayList: c.relayList, dmInbox: c.dmInbox), "lag never publishes")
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
        var (trail, page, plan) = secondSave(opened: old)
        sign(&trail, at: nil)
        XCTAssertEqual(trail.checks(opened: page, fresh: old, plan: plan).relayList, .ok)
        XCTAssertEqual(trail.checks(opened: page, fresh: old, plan: plan).dmInbox, .ok)
        XCTAssertEqual(trail.checks(opened: page, fresh: list("wss://nostr.land", at: 150), plan: plan).relayList, .changed)
        // Refused twice: still the old list, not the first refused one.
        trail.began(plan, opened: page)
        sign(&trail, at: nil)
        XCTAssertEqual(trail.checks(opened: page, fresh: old, plan: plan).relayList, .ok)
    }

    // MARK: - The guard is as strict as before

    func testARealChangeIsStillRefused() {
        let theirs = list("wss://nostr.land", at: 300)
        // On the first Save.
        let (_, _, plan) = secondSave(opened: none)
        XCTAssertEqual(RelaySaveTrail().checks(opened: none, fresh: theirs, plan: plan).relayList, .changed)
        // After our own Save, newer than it or in the same second.
        for at in [Int64(200), 300] {
            var (trail, page, next) = secondSave(opened: none)
            sign(&trail, at: at)
            let c = trail.checks(opened: page, fresh: theirs, plan: next)
            XCTAssertEqual(c.relayList, .changed)
            XCTAssertEqual(c.dmInbox, .changed)
            XCTAssertFalse(RelaySaveTrail.worthAnotherLook(c))
        }
    }

    func testAnUnansweredLookupIsStillUnknown() {
        var (trail, page, plan) = secondSave(opened: none)
        for signedAt in [Int64?.none, 200] {
            sign(&trail, at: signedAt)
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
                var (trail, page, plan) = secondSave(opened: opened)
                for step in 0..<2 {
                    if step == 1 { sign(&trail, at: signedAt) }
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
