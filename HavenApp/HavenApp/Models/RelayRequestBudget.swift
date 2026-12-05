import Foundation

/// How hard the background lookups lean on public relays. relay.damus.io bans,
/// and lists in public, IPs that send it too many requests in 24 h (Tod,
/// 2026-10-31); the iPhone and Mac sent it about 1,200 connections and 2,350
/// REQs a day, most of them from the three lookups below
/// (RESEARCH/NV_DAMUS_REQUEST_BUDGET.md). Damus stays a feed and broadcast
/// relay; it is only taken out of the lookups that fire on every scroll.
enum RelayRequestBudget {
    static let damus = "wss://relay.damus.io"

    /// primus.nostr1.com (Logen go 2026-11-29): a read-only index of the
    /// social graph's profiles, relay lists and follow lists. First in the
    /// look-ups, never alone (it misses people outside the graph), never in
    /// a published list (it refuses writes).
    /// RESEARCH/NV_PRIMUS_RELAY_CHECK_2026_11_29.md §3.
    static let primus = "wss://primus.nostr1.com"

    /// Asked for profile metadata on top of the Read relays (Android's
    /// `PROFILE_RELAYS`). purplepag.es had every profile tried (jack, ODELL,
    /// fiatjaf; 2026-10-06). offchain.pub dropped: it refuses connections
    /// (2026-10-12). relay.damus.io dropped: one batch every tick was most of
    /// the app's damus traffic (2026-10-31).
    static let profileIndexRelays = [
        primus,
        "wss://user.kindpag.es",
        "wss://purplepag.es",
        // index.hzrd149.com (Vertex) left the look-ups 2026-12-05 (LAUNCH-2):
        // it timed out on this hot path; Global search still asks it.
    ]

    /// How often queued profile lookups go out as one batch. Was 0.5 s.
    static let profileFlushInterval: TimeInterval = 2
    /// A profile REQ is closed after this, answered or not.
    static let profileSubscriptionSeconds: TimeInterval = 5

    /// Live rings ask the user's feed relays, like Android, and zap.stream
    /// once a day. zap.stream alone went stale: on 2026-11-01 its newest kind
    /// 30311 was 4.7 days old while another relay had 11 live streams from
    /// the last hour. Asking it on every scroll cost a launch connection for
    /// little (LAUNCH-2, 2026-12-05). Damus stays out; at most six relays.
    /// With no feed relays left, zap.stream is asked anyway.
    static func liveRingRelays(feedRelays: [String], askStreamRelay: Bool) -> [String] {
        var relays = askStreamRelay ? [LiveChat.streamRelay] : []
        for relay in feedRelays where relay != damus && !relays.contains(relay) {
            relays.append(relay)
        }
        if relays.isEmpty { relays = [LiveChat.streamRelay] }
        return Array(relays.prefix(liveRingMaxRelays))
    }

    /// The feed dashboard's live-count relays: the read relays, plus
    /// zap.stream on its daily turn (or when there is nothing else to ask).
    static func dashboardLiveRelays(readRelays: [String], askStreamRelay: Bool) -> [String] {
        var relays = readRelays
        if askStreamRelay && !relays.contains(LiveChat.streamRelay) { relays.append(LiveChat.streamRelay) }
        if relays.isEmpty { relays = [LiveChat.streamRelay] }
        return Array(relays.prefix(liveRingMaxRelays))
    }

    /// How often a live lookup at launch also asks zap.stream.
    static let liveRingStreamRelayInterval: TimeInterval = 24 * 60 * 60

    /// Whether this live-ring lookup asks zap.stream: never asked, or last
    /// asked a day or more ago (or a clock that went backwards).
    static func asksStreamRelay(lastAsked: Date?, now: Date) -> Bool {
        guard let lastAsked else { return true }
        let gap = now.timeIntervalSince(lastAsked)
        return gap >= liveRingStreamRelayInterval || gap < 0
    }
    static let liveRingMaxRelays = 6
    /// Pause before a live-ring batch goes out. Was 0.6 s.
    static let liveRingBatchDelay: TimeInterval = 3

    /// Missing notes are collected this long before one fetch goes out. Was 0.15 s.
    static let noteFetchWindow: TimeInterval = 1

    /// The last stop for a missing note, after its hints and the author's
    /// relays. relay.nostr.net and relay.fountain.fm found 112 of 172 notes
    /// still missing after the rest on 2026-10-16, the best pair of 20 tried.
    /// A quote in Logen's thread (Plural's, a2f86e95) was on fountain.fm
    /// alone. relay.damus.io dropped (2026-10-31).
    static let fallbackNoteRelays = [
        primus,
        "wss://nostr.wine",
        "wss://nostr.oxtr.dev",
        "wss://nostr.land",
        "wss://relay.nostrplebs.com",
        "wss://relay.snort.social",
        "wss://relay.primal.net",
        "wss://relay.nostr.net",
        "wss://relay.fountain.fm",
    ]
}
