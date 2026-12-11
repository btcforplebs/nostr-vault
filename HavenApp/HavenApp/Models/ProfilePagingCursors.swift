import Foundation

/// Where each relay is in paging back through one person's posts.
///
/// Every relay holds its own subset of someone's posts. Asking them all for
/// "older than the oldest post on the page" let one sparse relay set that
/// oldest post: its 50 posts reached back weeks, the next page started
/// there, and the posts in between were never asked for from the relays
/// that had them (Logen's profile, 12-10: 100 of 556 posts shown).
///
/// So each relay pages back from its own oldest post (`until(for:)`), and a
/// post is only shown once every relay that may still hold newer posts has
/// paged past it (`floor`). Posts below the floor wait in a held list until
/// the floor reaches them. That covers posts from any source: relays, the
/// feed, the last visit's snapshot.
struct ProfilePagingCursors: Equatable {
    enum State: Equatable {
        /// Asked, nothing known yet. Does not hold anything back.
        case unknown
        /// Sent a full page; may hold posts older than this (inclusive).
        case open(until: Int64)
        /// Has nothing older than what it sent.
        case exhausted
    }

    struct Relay: Equatable {
        var state: State = .unknown
        /// Rounds in a row the relay sent nothing and did not finish
        /// (timeout, CLOSED, failed connection). Two of them end it.
        var misses = 0
        var inRound = false
        var roundCount = 0
        var roundOldest: Int64?
    }

    /// The REQ `limit`: a relay that sent this many may have more.
    let limit: Int
    private(set) var relays: [String: Relay] = [:]

    init(limit: Int) { self.limit = limit }

    // MARK: - Rounds

    /// A REQ went to `relay` (the opening load or a page of older posts).
    mutating func beginRound(_ relay: String) {
        var r = relays[relay] ?? Relay()
        r.inRound = true
        r.roundCount = 0
        r.roundOldest = nil
        relays[relay] = r
    }

    /// A post of this person's arrived from `relay` for the round in flight.
    /// Posts outside a round (the opening subscription stays open for new
    /// posts) say nothing about how far back the relay reaches.
    mutating func received(_ relay: String, at createdAt: Int64) {
        guard var r = relays[relay], r.inRound else { return }
        r.roundCount += 1
        r.roundOldest = min(r.roundOldest ?? createdAt, createdAt)
        relays[relay] = r
    }

    /// EOSE (`finished`), or CLOSED / timeout / failed connection.
    mutating func answered(_ relay: String, finished: Bool) {
        guard var r = relays[relay], r.inRound else { return }
        r.inRound = false
        if r.roundCount >= limit, let oldest = r.roundOldest {
            // A full page: there may be more below its oldest post.
            r.state = .open(until: oldest)
            r.misses = 0
        } else if finished {
            // Everything it has at or before the cursor came back.
            r.state = .exhausted
            r.misses = 0
        } else if r.roundCount > 0, let oldest = r.roundOldest {
            // Cut short partway: page on from what did arrive.
            r.state = .open(until: oldest)
            r.misses = 0
        } else {
            r.misses += 1
            if r.misses >= 2 { r.state = .exhausted }
        }
        relays[relay] = r
    }

    /// Ends the rounds of `keys` still in flight as unanswered: the page's
    /// fallback timer fired before these relays said anything.
    mutating func endRounds<S: Sequence>(_ keys: S) where S.Element == String {
        for key in keys where relays[key]?.inRound == true {
            answered(key, finished: false)
        }
    }

    // MARK: - Reading

    /// Posts older than this wait: a relay that may still hold posts above
    /// them has not paged that far. The newest cursor of the open relays;
    /// nil when none is open (everything shows).
    var floor: Int64? {
        relays.values.compactMap { if case .open(let until) = $0.state { return until } else { return nil } }.max()
    }

    func shows(_ createdAt: Int64) -> Bool {
        floor.map { createdAt >= $0 } ?? true
    }

    /// A relay that may still hold older posts.
    var hasMore: Bool {
        relays.values.contains { $0.state != .exhausted }
    }

    /// The `until` for this relay's next page: its own cursor, `fallback`
    /// for a relay never heard from, nil for one with nothing older.
    func until(for relay: String, fallback: Int64?) -> Int64? {
        switch relays[relay]?.state ?? .unknown {
        case .exhausted: return nil
        case .unknown: return fallback
        case .open(let until): return until
        }
    }

    /// The next page of older posts: each relay's `until`, once per key, in
    /// order, leaving out relays with nothing older. A relay never heard
    /// from (still `.unknown`, say after missing the answer timeout) is
    /// asked from `newestKnown`, the newest post known. Asking it from the
    /// oldest post skipped everything it held in between (Tron 12-11: a
    /// Dec 3 to Nov 5 gap); the repeats it sends back are dropped.
    func nextPage(_ keys: [String], newestKnown: Int64?) -> [(key: String, until: Int64)] {
        var seen = Set<String>()
        return keys.compactMap { key in
            guard seen.insert(key).inserted, let until = until(for: key, fallback: newestKnown) else { return nil }
            return (key, until)
        }
    }

    /// Splits posts into those shown and those held under the floor.
    func split<T>(_ items: [T], createdAt: (T) -> Int64) -> (shown: [T], held: [T]) {
        guard let floor else { return (items, []) }
        var shown: [T] = [], held: [T] = []
        for item in items {
            if createdAt(item) >= floor { shown.append(item) } else { held.append(item) }
        }
        return (shown, held)
    }
}
