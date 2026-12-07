import XCTest
@testable import MediaLogic

final class ProfilePostsLoadPlanTests: XCTestCase {
    func testNoRelayListAsksTheBigPublicRelays() {
        XCTAssertEqual(
            ProfilePostsLoadPlan.fallbackRelays(writeRelays: nil, asked: []),
            ["wss://primus.nostr1.com", "wss://relay.primal.net", "wss://relay.snort.social"])
    }

    func testListWithNoWriteRelaysCountsAsNoList() {
        XCTAssertEqual(ProfilePostsLoadPlan.fallbackRelays(writeRelays: [], asked: []).count, 3)
    }

    func testKnownWriteRelaysNeedNoFallback() {
        XCTAssertEqual(
            ProfilePostsLoadPlan.fallbackRelays(writeRelays: ["wss://relay.example.com"], asked: []),
            [])
    }

    func testFallbackSkipsRelaysAlreadyAskedInAnySpelling() {
        let asked: Set<String> = [ProfilePostsLoadPlan.relayKey("wss://Relay.Primal.net/")]
        XCTAssertEqual(
            ProfilePostsLoadPlan.fallbackRelays(writeRelays: nil, asked: asked),
            ["wss://primus.nostr1.com", "wss://relay.snort.social"])
    }

    func testEmptyLoadWithASilentRelayRetriesOnce() {
        XCTAssertTrue(ProfilePostsLoadPlan.shouldRetry(postsFound: 0, alreadyRetried: false, everyRelayFinished: false))
        XCTAssertFalse(ProfilePostsLoadPlan.shouldRetry(postsFound: 0, alreadyRetried: true, everyRelayFinished: false))
        XCTAssertFalse(ProfilePostsLoadPlan.shouldRetry(postsFound: 1, alreadyRetried: false, everyRelayFinished: false))
    }

    /// Sweep 11-01 #5: every relay sent EOSE with nothing, so the profile has
    /// no posts. A second load only held "Loading…" for up to 36 s.
    func testEmptyLoadEveryRelayFinishedDoesNotRetry() {
        XCTAssertFalse(ProfilePostsLoadPlan.shouldRetry(postsFound: 0, alreadyRetried: false, everyRelayFinished: true))
    }

    /// The relay list lookup must outlast fetchRelayList's own 10 s window,
    /// and a late relay gets a full answer window of its own.
    func testTimeoutsCoverTheLookup() {
        XCTAssertGreaterThanOrEqual(ProfilePostsLoadPlan.relayListTimeout, 10)
        XCTAssertGreaterThanOrEqual(ProfilePostsLoadPlan.relayAnswerTimeout, 8)
    }

    // MARK: - Which relays an open asks (profile load measure 12-07, fix 3)

    /// Dead relays in someone's list held "Loading…" for the full 8 s.
    func testWriteRelaysSkipDeadRelays() {
        XCTAssertEqual(
            ProfilePostsLoadPlan.writeRelaysToAsk(
                ["wss://nostr.hiharding.com/", "wss://nos.lol/", "wss://offchain.pub/"], asked: []),
            ["wss://nostr.hiharding.com/"])
    }

    /// A dead or already-asked relay leaves room for the next one on the list.
    func testWriteRelaysTakeThreeLiveNewOnes() {
        let asked: Set<String> = [ProfilePostsLoadPlan.relayKey("wss://relay.primal.net")]
        XCTAssertEqual(
            ProfilePostsLoadPlan.writeRelaysToAsk(
                ["wss://relay.primal.net/", "wss://relay2.angor.io/", "wss://nos.lol", "wss://a.example", "wss://b.example"],
                asked: asked),
            ["wss://relay2.angor.io/", "wss://a.example", "wss://b.example"])
    }

    /// "wss://relay.primal.net" (read) and "wss://relay.primal.net/" (their
    /// list) opened two sockets to the same relay.
    func testOpeningRelaysOneSocketPerRelay() {
        XCTAssertEqual(
            ProfilePostsLoadPlan.openingRelays(
                local: "ws://127.0.0.1:3355",
                readRelays: ["wss://relay.primal.net", "wss://relay.btcforplebs.com"],
                writeRelays: ["wss://relay.primal.net/", "wss://nos.lol/", "wss://relay.nogood.tech/"]),
            ["ws://127.0.0.1:3355", "wss://relay.primal.net", "wss://relay.btcforplebs.com", "wss://relay.nogood.tech/"])
    }

    func testOpeningRelaysWithoutLocalOrList() {
        XCTAssertEqual(
            ProfilePostsLoadPlan.openingRelays(local: nil, readRelays: ["wss://a.example", "wss://A.example/"], writeRelays: nil),
            ["wss://a.example"])
    }

    /// A list of nothing but dead relays falls back to the big public relays.
    func testOnlyDeadWriteRelaysCountsAsNoList() {
        XCTAssertEqual(ProfilePostsLoadPlan.fallbackRelays(writeRelays: ["wss://nos.lol", "wss://offchain.pub"], asked: []).count, 3)
    }

    // MARK: - Ending "Loading…" early (fix 4)

    func testEndsEarlyOnceOneOfTheirRelaysHasSentEverything() {
        XCTAssertTrue(ProfilePostsLoadPlan.canEndEarly(
            postsFound: 9, lookupPending: false, readPending: 1, writeAsked: 3, writeFinished: 1))
    }

    func testNoPostsWaitsForEveryRelay() {
        XCTAssertFalse(ProfilePostsLoadPlan.canEndEarly(
            postsFound: 0, lookupPending: false, readPending: 0, writeAsked: 3, writeFinished: 3))
    }

    /// Their relays are not known yet: the posts so far may be a sliver.
    func testRelayListLookupInFlightWaits() {
        XCTAssertFalse(ProfilePostsLoadPlan.canEndEarly(
            postsFound: 9, lookupPending: true, readPending: 0, writeAsked: 0, writeFinished: 0))
    }

    func testNoneOfTheirRelaysFinishedWaits() {
        XCTAssertFalse(ProfilePostsLoadPlan.canEndEarly(
            postsFound: 9, lookupPending: false, readPending: 0, writeAsked: 2, writeFinished: 0))
    }

    /// No write relays asked at all: every read relay must have answered.
    func testWithoutTheirRelaysTheReadRelaysDecide() {
        XCTAssertFalse(ProfilePostsLoadPlan.canEndEarly(
            postsFound: 4, lookupPending: false, readPending: 1, writeAsked: 0, writeFinished: 0))
        XCTAssertTrue(ProfilePostsLoadPlan.canEndEarly(
            postsFound: 4, lookupPending: false, readPending: 0, writeAsked: 0, writeFinished: 0))
    }
}
