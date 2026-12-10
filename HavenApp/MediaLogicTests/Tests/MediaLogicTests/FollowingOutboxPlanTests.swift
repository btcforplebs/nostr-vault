import XCTest
@testable import MediaLogic

/// Following's outbox rule (Logen 2026-12-10): two of each follow's own
/// relays, at most 20 extra, dead / refusing / index-only relays never used,
/// and the public relays only when the user said yes.
final class FollowingOutboxPlanTests: XCTestCase {
    private let feed = ["wss://nostr.wine", "wss://relay.snort.social", "wss://relay.btcforplebs.com"]

    private func following(_ follows: [String], _ lists: [String: [String]],
                           unreachable: [String] = [], fallback: [String] = []) -> [String: [String]] {
        FeedOutboxPlan.plan(follows: follows, writeRelays: lists, feedRelays: feed,
                            unreachableRelays: unreachable, fallbackRelays: fallback,
                            coverage: FeedOutboxPlan.followingCoverage,
                            maxExtraRelays: FeedOutboxPlan.followingMaxExtraRelays)
    }

    /// The measured case: nostr.wine "covered" c44ab6ee, whose notes were on
    /// primal. Listing a feed relay now counts as one of two, so their other
    /// relay is asked too. The old rule (coverage 1) asked nothing.
    func testAFeedRelayOnTheirListIsOnlyOneOfTwo() {
        let lists = ["c44": ["wss://nostr.wine", "wss://relay.primal.net"]]
        XCTAssertEqual(following(["c44"], lists), ["wss://relay.primal.net": ["c44"]])
        XCTAssertTrue(FeedOutboxPlan.plan(follows: ["c44"], writeRelays: lists, feedRelays: feed).isEmpty)
    }

    /// Two relays each, the widest first; a follow listing one relay needs
    /// only that one, and two feed relays on a list need nothing extra.
    func testEachFollowOnTwoOfTheirRelays() {
        let plan = following(["a", "b", "c", "d"], [
            "a": ["wss://x.example", "wss://y.example", "wss://z.example"],
            "b": ["wss://x.example", "wss://y.example"],
            "c": ["wss://x.example"],
            "d": ["wss://nostr.wine", "wss://relay.snort.social", "wss://x.example"],
        ])
        XCTAssertEqual(plan, ["wss://x.example": ["a", "b", "c"], "wss://y.example": ["a", "b"]])
    }

    func testCapIsTwenty() {
        var lists: [String: [String]] = [:]
        for i in 0..<40 { lists["p\(i)"] = [String(format: "wss://r%02d.example", i)] }
        XCTAssertEqual(following(Array(lists.keys), lists).count, 20)
    }

    /// Down, refusing, dead and index-only relays are never picked and never
    /// count: the follow is asked on the next of their relays.
    func testUnservingRelaysAreSkipped() {
        let plan = following(["a"], ["a": ["wss://purplepag.es", "wss://relay.eu.whitenoise.chat",
                                           "wss://nos.lol", "wss://good.example"]],
                             unreachable: ["wss://relay.eu.whitenoise.chat", "wss://nos.lol"])
        XCTAssertEqual(plan, ["wss://good.example": ["a"]])
    }

    /// Off (the default): follows with no relay list get no extra relay.
    /// On: the public relays not already asked are added for them, and a
    /// listed follow those relays reach counts it toward their two.
    func testPublicRelaysOnlyWhenChosen() {
        let lists = ["l": ["wss://relay.primal.net", "wss://q.example", "wss://r.example"]]
        XCTAssertEqual(following(["n", "l"], lists),
                       ["wss://q.example": ["l"], "wss://r.example": ["l"]])
        let on = following(["n", "l"], lists, fallback: FeedOutboxPlan.publicFallbackRelays)
        // snort and btcforplebs are feed relays already: only Primal is added.
        XCTAssertEqual(on, ["wss://relay.primal.net": ["l", "n"], "wss://q.example": ["l"]])
    }

    func testUnlistedCountsNoListAndOnlyUnusableLists() {
        let lists = ["a": ["wss://x.example"], "b": ["ws://plain.example", "wss://purplepag.es"],
                     "c": ["wss://nos.lol"]]
        XCTAssertEqual(FeedOutboxPlan.unlisted(follows: ["a", "b", "c", "d"], writeRelays: lists,
                                               unreachableRelays: ["wss://nos.lol"]), ["b", "c", "d"])
    }

    // MARK: The card's count

    /// No number while a list was asked for less than 20 s ago: it may still
    /// be on its way, and the card must not call it missing.
    func testCardCountWaitsForTheAsksToSettle() {
        let lists = ["a": ["wss://x.example"]]
        XCTAssertNil(FollowingPublicRelays.unlistedCount(follows: ["a", "b"], writeRelays: lists,
                                                         askedAt: ["b": 990], unreachable: [], now: 1_000))
        XCTAssertNil(FollowingPublicRelays.unlistedCount(follows: ["a", "b"], writeRelays: lists,
                                                         askedAt: [:], unreachable: [], now: 1_000))
        XCTAssertEqual(FollowingPublicRelays.unlistedCount(follows: ["a", "b"], writeRelays: lists,
                                                           askedAt: ["b": 900], unreachable: [], now: 1_000), 1)
    }

    func testCardText() {
        XCTAssertEqual(FollowingPublicRelays.cardText(count: 366),
                       "366 people you follow have no relay list. Look for their notes on public relays?")
        XCTAssertEqual(FollowingPublicRelays.settingLabel,
                       "Also look on public relays (Primal, Snort, btcforplebs)")
    }
}
