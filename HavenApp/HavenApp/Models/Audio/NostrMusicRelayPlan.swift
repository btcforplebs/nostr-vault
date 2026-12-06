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

    /// The relay asked, only as a fallback, for follows whose own relays
    /// returned no songs: it holds most gruuv songs (Logen 2026-12-06, gruuv
    /// fit item 6). Always asked with those authors only, never for everyone.
    static let fallbackRelay = "wss://drops.basspistol.org"

    /// Follows that returned no song events at all from their own relays.
    static func fallbackAuthors(_ authors: [String], found: Set<String>) -> [String] {
        let have = Set(found.map { $0.lowercased() })
        return Array(Set(authors.filter { !have.contains($0.lowercased()) })).sorted()
    }

    /// One relay ask paged with `until`, so a bulk uploader's newest songs
    /// don't crowd out everyone else's under the per-ask limit (gruuv fit
    /// item 1). Asks again while a full page brought new events, with
    /// `until` = the oldest `created_at` seen in it, at most `maxPages` times.
    /// `fetch(until)` returns `(id, createdAt, event)` triples.
    static func paged<Event>(limit: Int, maxPages: Int = 8,
                             fetch: (_ until: Int?) async -> [(id: String, createdAt: Int, event: Event)]) async -> [Event] {
        var seen = Set<String>()
        var out: [Event] = []
        var until: Int? = nil
        for _ in 0..<maxPages {
            let page = await fetch(until)
            var fresh = 0
            for item in page where seen.insert(item.id).inserted { out.append(item.event); fresh += 1 }
            guard page.count >= limit, fresh > 0, let oldest = page.map(\.createdAt).min() else { break }
            until = oldest
        }
        return out
    }
}
