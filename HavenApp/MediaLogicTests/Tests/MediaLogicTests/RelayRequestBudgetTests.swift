import XCTest
@testable import MediaLogic

/// relay.damus.io bans IPs that send it too many requests a day (2026-10-31):
/// the lookups that fire on every scroll leave it out and batch more slowly.
final class RelayRequestBudgetTests: XCTestCase {
    func testScrollLookupsLeaveDamusOut() {
        XCTAssertFalse(RelayRequestBudget.profileIndexRelays.contains(RelayRequestBudget.damus))
        XCTAssertFalse(RelayRequestBudget.fallbackNoteRelays.contains(RelayRequestBudget.damus))
        XCTAssertFalse(RelayRequestBudget.liveRingRelays(feedRelays: [RelayRequestBudget.damus], askStreamRelay: true).contains(RelayRequestBudget.damus))
    }

    /// zap.stream alone went stale (2026-11-01); rings also ask the feed relays.
    func testLiveRingAsksZapStreamAndFeedRelays() {
        XCTAssertEqual(RelayRequestBudget.liveRingRelays(feedRelays: [], askStreamRelay: true), ["wss://relay.zap.stream"])
        XCTAssertEqual(RelayRequestBudget.liveRingRelays(feedRelays: ["wss://nos.lol", RelayRequestBudget.damus,
                                                                      "wss://relay.zap.stream", "wss://nos.lol"], askStreamRelay: true),
                       ["wss://relay.zap.stream", "wss://nos.lol"])
        let many = (1...10).map { "wss://r\($0).example" }
        XCTAssertEqual(RelayRequestBudget.liveRingRelays(feedRelays: many, askStreamRelay: true).count, RelayRequestBudget.liveRingMaxRelays)
    }

    /// LAUNCH-2: zap.stream is not asked on every scroll, only on its daily turn.
    func testLiveRingAsksZapStreamOnlyOnItsTurn() {
        XCTAssertEqual(RelayRequestBudget.liveRingRelays(feedRelays: ["wss://a.example", RelayRequestBudget.damus], askStreamRelay: false),
                       ["wss://a.example"])
        // Nowhere else to ask: zap.stream anyway, so rings never go dark.
        XCTAssertEqual(RelayRequestBudget.liveRingRelays(feedRelays: [RelayRequestBudget.damus], askStreamRelay: false),
                       ["wss://relay.zap.stream"])
    }

    func testDashboardLiveCountAsksZapStreamOnlyOnItsTurn() {
        let read = ["wss://a.example", "wss://b.example"]
        XCTAssertEqual(RelayRequestBudget.dashboardLiveRelays(readRelays: read, askStreamRelay: false), read)
        XCTAssertEqual(RelayRequestBudget.dashboardLiveRelays(readRelays: read, askStreamRelay: true), read + ["wss://relay.zap.stream"])
        XCTAssertEqual(RelayRequestBudget.dashboardLiveRelays(readRelays: [], askStreamRelay: false), ["wss://relay.zap.stream"])
        let many = (1...10).map { "wss://r\($0).example" }
        XCTAssertEqual(RelayRequestBudget.dashboardLiveRelays(readRelays: many, askStreamRelay: true).count, 6)
    }

    func testZapStreamTurnIsOnceADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(RelayRequestBudget.asksStreamRelay(lastAsked: nil, now: now))
        XCTAssertFalse(RelayRequestBudget.asksStreamRelay(lastAsked: now, now: now))
        XCTAssertFalse(RelayRequestBudget.asksStreamRelay(lastAsked: now.addingTimeInterval(-23 * 3600), now: now))
        XCTAssertTrue(RelayRequestBudget.asksStreamRelay(lastAsked: now.addingTimeInterval(-24 * 3600), now: now))
        // A clock set back must not lock zap.stream out until it catches up.
        XCTAssertTrue(RelayRequestBudget.asksStreamRelay(lastAsked: now.addingTimeInterval(3600), now: now))
    }

    /// LAUNCH-2: index.hzrd149.com timed out on the launch look-ups; only
    /// Global search, which the user starts, still asks it.
    func testWotIndexOnlyInSearch() {
        let wot = "wss://index.hzrd149.com"
        XCTAssertFalse(RelayRequestBudget.profileIndexRelays.contains(wot))
        XCTAssertFalse(RelayDraft.indexers.contains(wot))
        XCTAssertTrue(SearchRelayDefaults.relays.contains(wot))
    }

    func testLookupsStillHaveSomewhereToAsk() {
        XCTAssertTrue(RelayRequestBudget.profileIndexRelays.contains("wss://purplepag.es"))
        // The two last stops that found most missing notes on 2026-10-16.
        XCTAssertEqual(Array(RelayRequestBudget.fallbackNoteRelays.suffix(2)),
                       ["wss://relay.nostr.net", "wss://relay.fountain.fm"])
    }

    func testBatchWindows() {
        XCTAssertEqual(RelayRequestBudget.profileFlushInterval, 2)
        XCTAssertEqual(RelayRequestBudget.liveRingBatchDelay, 3)
        XCTAssertEqual(RelayRequestBudget.noteFetchWindow, 1)
        // A socket closes only after several ticks without use, and a REQ is
        // closed before the next one could pile onto it twice over.
        XCTAssertGreaterThan(LookupSocketPool.defaultIdle, RelayRequestBudget.profileFlushInterval * 5)
        XCTAssertLessThan(RelayRequestBudget.profileSubscriptionSeconds, LookupSocketPool.defaultIdle)
    }

    /// The services read the budget, not their own copies of the old numbers.
    func testServicesUseTheBudget() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp/Services").standardized
        func src(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let profiles = try src("Nostr/NostrService+Profiles.swift")
        XCTAssertTrue(profiles.contains("Timer.publish(every: RelayRequestBudget.profileFlushInterval"))
        XCTAssertTrue(profiles.contains("timeout: RelayRequestBudget.profileSubscriptionSeconds"))
        XCTAssertFalse(profiles.contains("for url in uniqueRelays {\n            let client = WebSocketClient()"))
        XCTAssertTrue(try src("NostrService.swift").contains("static let profileIndexRelays = RelayRequestBudget.profileIndexRelays"))
        XCTAssertTrue(try src("FeedService.swift").contains("static let fallbackNoteRelays = RelayRequestBudget.fallbackNoteRelays"))
        XCTAssertTrue(try src("Feed/FeedService+NoteFetching.swift").contains("withTimeInterval: RelayRequestBudget.noteFetchWindow"))
        let live = try src("LiveStatusService.swift")
        XCTAssertTrue(live.contains("RelayRequestBudget.liveRingBatchDelay"))
        XCTAssertTrue(live.contains("RelayRequestBudget.liveRingRelays(feedRelays: ConfigService.shared.config.activeFeedRelays,"))
        XCTAssertTrue(live.contains("askStreamRelay: LiveStreamRelayTurn.take())"))
        XCTAssertTrue(try src("LiveStreamRelayTurn.swift").contains("RelayRequestBudget.asksStreamRelay(lastAsked: last, now: now)"))
        // The dashboard's live count, the other launch path, takes the same turn.
        let dashboard = try src("FeedDashboardStore.swift")
        XCTAssertTrue(dashboard.contains("RelayRequestBudget.dashboardLiveRelays(readRelays: config.readRelays,"))
        XCTAssertTrue(dashboard.contains("askStreamRelay: LiveStreamRelayTurn.take())"))
        XCTAssertFalse(dashboard.contains("LiveFeedService.relayURLs"))
        XCTAssertFalse(live.contains("LiveFeedService.relayURLs"))
    }
}

/// A-O7 (Logen go 2026-11-29): primus leads the look-ups, never alone and
/// never anywhere that publishes; damus and nos.lol in no default.
final class PrimusLookupTests: XCTestCase {
    func testPrimusFirstInLookupsBesideOpenRelays() {
        for list in [RelayRequestBudget.profileIndexRelays, RelayRequestBudget.fallbackNoteRelays,
                     ProfilePostsLoadPlan.noRelayListFallback] {
            XCTAssertEqual(list.first, "wss://primus.nostr1.com")
            XCTAssertGreaterThan(list.count, 1, "never alone: primus misses strangers")
        }
    }

    func testPrimusNeverInAPublishedDefault() {
        let published = HavenConfig.starterRelays + HavenConfig.default.dmRelays + HavenConfig.fallbackWriteRelays
            + RelayMatrix.recommended + RelayMatrix.wellKnownRelays
        XCTAssertFalse(published.contains(RelayRequestBudget.primus))
    }

    func testNoDamusOrNosLolInLookupsOrChat() {
        for url in RelayRequestBudget.profileIndexRelays + RelayRequestBudget.fallbackNoteRelays
            + ProfilePostsLoadPlan.noRelayListFallback + LiveChat.defaultChatRelays {
            XCTAssertFalse(url.contains("damus") || url.contains("nos.lol"), url)
        }
    }
}
