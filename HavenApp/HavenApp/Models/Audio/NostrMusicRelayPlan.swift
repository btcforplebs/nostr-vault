import Foundation

/// Which relays the Music tab asks for whose songs (Audio plan B3; Logen
/// 2026-12-01: each author's own relays, not one music relay for everyone).
///
/// - An author with a NIP-65 list is asked only on relays in that list: the
///   user's read relays that the list names, else the outbox relays
///   `FeedOutboxPlan` picks to cover them (at most 8 extra sockets).
/// - An author with no list yet, or whose listed relays are all down right
///   now, is asked on the user's read relays, the only relays we can reach
///   for them (the feed's outbox plan does the same).
enum NostrMusicRelayPlan {
    /// relay URL → authors to ask it for (sorted).
    static func plan(authors: [String], writeRelays: [String: [String]], readRelays: [String],
                     unreachableRelays: Set<String> = []) -> [String: [String]] {
        let down = Set(unreachableRelays.compactMap(FeedOutboxPlan.normalizedKey))
        let reads = readRelays.filter { raw in
            FeedOutboxPlan.normalizedKey(raw).map { !down.contains($0) } ?? false
        }
        var result: [String: Set<String>] = [:]
        for author in Set(authors) {
            let listed = Set((writeRelays[author] ?? []).compactMap(FeedOutboxPlan.normalizedKey))
                .subtracting(down)
            if listed.isEmpty {
                for relay in reads { result[relay, default: []].insert(author) }
                continue
            }
            for relay in reads where FeedOutboxPlan.normalizedKey(relay).map(listed.contains) == true {
                result[relay, default: []].insert(author)
            }
        }
        let extras = FeedOutboxPlan.plan(follows: authors, writeRelays: writeRelays, feedRelays: reads,
                                         unreachableRelays: Array(unreachableRelays))
        for (relay, picked) in extras { result[relay, default: []].formUnion(picked) }
        return result.filter { !$0.value.isEmpty }.mapValues { $0.sorted() }
    }
}
