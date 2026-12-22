import XCTest
@testable import MediaLogic

/// Settings > Relays across lookups (Tron, follow-up to #4021): a lookup only
/// fills the account it asked for, and Check again after a Save neither brings
/// back the false "another app" refusal nor drops the Save's edits.
final class RelaySaveTrailReloadTests: XCTestCase {
    private let jobs: Set<RelayMatrix.Job> = [.read, .write, .dms]

    private func list(_ url: String, at: Int64) -> RelayDraft.Published {
        RelayDraft.Published(read: [url], write: [url], dms: [url], relayListKnown: true, dmListKnown: true,
                             relayListAt: at, dmListAt: at)
    }

    /// A page showing `opened` with one relay added: its state after Save, and that Save's plan.
    private func edit(_ opened: RelayDraft.Published, add url: String) -> (saved: RelayDraft.Published, plan: RelayDraft.Plan) {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        let s = RelayDraft.add(RelayDraft.start(lists, published: opened), url: url, jobs: jobs)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        return (RelayDraft.saved(s, plan: plan).published, plan)
    }

    private func sign(_ trail: inout RelaySaveTrail, _ save: UUID, at: Int64?) {
        trail.settled(.relayList, signedAt: at, of: save)
        trail.settled(.dmInbox, signedAt: at, of: save)
    }

    // MARK: - 1. A lookup from another account

    func testALookupFromBeforeASwitchNeverFillsTheNextAccount() {
        var trail = RelaySaveTrail()
        let a = trail.visit("npubA")
        XCTAssertTrue(trail.isStill(a, account: "npubA"))
        trail.switchedAccount()
        XCTAssertFalse(trail.isStill(a, account: "npubB"))
        trail.switchedAccount()
        XCTAssertFalse(trail.isStill(a, account: "npubA"), "A to B to A: the first visit's answer isn't the second's")
        XCTAssertTrue(trail.isStill(trail.visit("npubA"), account: "npubA"))
    }

    // MARK: - 2. A Save as the live account

    /// The account changed and the page hasn't heard yet.
    func testASaveStopsWhenTheLiveAccountIsAnotherOne() {
        let trail = RelaySaveTrail()
        let a = trail.visit("npubA")
        XCTAssertFalse(trail.isStill(a, account: "npubB"))
        XCTAssertTrue(trail.isStill(a, account: "npubA"))
    }

    // MARK: - 3. Check again after a Save

    /// The signer refused, another app then changed the list, and Check again showed it.
    func testCheckAgainAfterARefusedSaveComparesWithWhatThePageShows() {
        let old = list("wss://nostr.wine", at: 100), now = list("wss://nostr.land", at: 150)
        var trail = RelaySaveTrail()
        let save = trail.began(edit(old, add: "wss://relay.damus.io").plan, opened: old)
        sign(&trail, save, at: nil)
        XCTAssertTrue(trail.reloads(from: now))
        let next = edit(now, add: "wss://relay.primal.net").plan
        let same = trail.checks(opened: now, fresh: now, plan: next)
        XCTAssertEqual(same.relayList, .ok, "no false alarm")
        XCTAssertEqual(same.dmInbox, .ok)
        // Another app puts the older list back: a real change.
        let back = trail.checks(opened: now, fresh: list("wss://nostr.wine", at: 300), plan: next)
        XCTAssertEqual(back.relayList, .changed)
        XCTAssertEqual(back.dmInbox, .changed)
    }

    /// Check again while the Save is still at the signer: the page stays, and
    /// each answer the signer can give still settles it.
    func testCheckAgainWhileTheSignerIsAskedKeepsTheSave() {
        let old = list("wss://nostr.wine", at: 100)
        for answer in [Int64?.none, 200] {
            let first = edit(old, add: "wss://relay.damus.io")
            var trail = RelaySaveTrail()
            let save = trail.began(first.plan, opened: old)
            XCTAssertFalse(trail.reloads(from: old), "the page keeps the Save's edits")
            let next = edit(first.saved, add: "wss://relay.primal.net").plan
            XCTAssertEqual(trail.checks(opened: first.saved, fresh: old, plan: next).relayList, .signing)
            XCTAssertEqual(trail.checks(opened: first.saved, fresh: old, plan: next).dmInbox, .signing)
            sign(&trail, save, at: answer)
            let after = trail.checks(opened: first.saved, fresh: old, plan: next)
            XCTAssertEqual(after.relayList, answer == nil ? .ok : .lagging)
            XCTAssertEqual(after.dmInbox, answer == nil ? .ok : .lagging)
            // Refused: the page may start again. Signed: not from the older copy.
            XCTAssertEqual(trail.reloads(from: old), answer == nil)
        }
    }

    /// Signed, but the lookup still brings the older copy, or none.
    func testCheckAgainNeverGoesBackBehindASignedSave() {
        let old = list("wss://nostr.wine", at: 100)
        let first = edit(old, add: "wss://relay.damus.io")
        var trail = RelaySaveTrail()
        let save = trail.began(first.plan, opened: old)
        sign(&trail, save, at: 200)
        XCTAssertFalse(trail.reloads(from: old))
        XCTAssertFalse(trail.reloads(from: RelayDraft.Published(relayListKnown: true, dmListKnown: true)))
        var landed = first.saved
        landed.relayListAt = 200
        XCTAssertFalse(trail.reloads(from: landed), "the DM inbox is still the older one")
        landed.dmListAt = 200
        XCTAssertTrue(trail.reloads(from: landed))
        XCTAssertTrue(trail.reloads(from: list("wss://nostr.land", at: 300)), "a newer list from another app")
    }

    /// Reloading never lets a real change or an unanswered lookup through.
    func testTheGuardIsAsStrictAfterAReload() {
        let old = list("wss://nostr.wine", at: 100)
        for answer in [Int64?.none, 200] {
            var trail = RelaySaveTrail()
            let save = trail.began(edit(old, add: "wss://relay.damus.io").plan, opened: old)
            sign(&trail, save, at: answer)
            let shown = list("wss://nostr.land", at: 250)
            XCTAssertTrue(trail.reloads(from: shown))
            let next = edit(shown, add: "wss://relay.primal.net").plan
            for fresh in [old, list("wss://nos.lol", at: 300), RelayDraft.Published()] {
                let plain = RelaysPageLogic.checks(opened: shown, fresh: fresh, plan: next)
                let c = trail.checks(opened: shown, fresh: fresh, plan: next)
                XCTAssertNotEqual(plain.relayList, .ok)
                XCTAssertNotEqual(c.relayList, .ok)
                XCTAssertNotEqual(c.dmInbox, .ok)
            }
        }
    }
}
