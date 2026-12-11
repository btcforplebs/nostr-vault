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

    /// Off: follows with no relay list get no extra relay.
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

    // MARK: The setting

    func testSettingLabel() {
        XCTAssertEqual(FollowingPublicRelays.settingLabel,
                       "Also look on public relays (Primal, Snort, btcforplebs)")
    }

    private func load(_ edit: (inout [String: Any]) -> Void) throws -> HavenConfig {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(HavenConfig.default)) as? [String: Any])
        edit(&json)
        return try JSONDecoder().decode(HavenConfig.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// New installs start with the public relays on.
    func testOnByDefault() {
        XCTAssertEqual(HavenConfig.default.followingPublicRelays, true)
        XCTAssertTrue(HavenConfig.default.followingPublicRelaysOnV1)
    }

    /// Once (2026-12-11): a config saved before the flag turns the switch on,
    /// whether the old card was never answered or answered "Not now".
    func testTurnsOnOnceForExistingConfigs() throws {
        for old in [nil, false, true] as [Bool?] {
            let config = try load {
                $0["followingPublicRelaysOnV1"] = nil
                $0["followingPublicRelays"] = old
            }
            XCTAssertEqual(config.followingPublicRelays, true, "saved \(String(describing: old))")
            XCTAssertTrue(config.followingPublicRelaysOnV1)
        }
    }

    /// After the one-time switch, turning it off in Settings sticks.
    func testOffAfterTheMigrationStaysOff() throws {
        var config = try load { $0["followingPublicRelaysOnV1"] = nil; $0["followingPublicRelays"] = false }
        config.followingPublicRelays = false
        let again = try JSONDecoder().decode(HavenConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(again.followingPublicRelays, false)
    }
}
