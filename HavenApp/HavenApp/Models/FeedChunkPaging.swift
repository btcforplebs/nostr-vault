import Foundation

/// How Following asks a relay for a thousand follows without losing most of
/// them (Logen 2026-12-10).
///
/// It sent one filter with every follow and `limit 500`. Measured on 1,066
/// follows over 7 days: relay.btcforplebs.com answered that with nothing at
/// all, snort answered only the first ~380 places of the list, and every
/// other relay hit the 500 cap within 14-37 hours. The same REQ split into
/// filters of 100 authors, each with its own limit, brought back 4,629 /
/// 3,090 / 4,176 / 4,135 / 5,429 notes from btcforplebs / snort / nos.social
/// / nostr.wine / primal. Relays apply `limit` per filter, and one REQ still
/// ends in one EOSE, so the load count is unchanged.
enum FeedAuthorChunks {
    static let maxAuthors = 100

    /// Sorted and de-duplicated first, so the same follow set always splits
    /// the same way and a relay's page cursors stay meaningful.
    static func chunks(_ authors: [String], size: Int = maxAuthors) -> [[String]] {
        let sorted = Array(Set(authors)).sorted()
        guard size > 0 else { return [sorted] }
        return stride(from: 0, to: sorted.count, by: size).map {
            Array(sorted[$0..<min($0 + size, sorted.count)])
        }
    }

    /// One filter per chunk, each a copy of `base` with its authors (and its
    /// own `until` when given). A nil `until` keeps the base's.
    static func filters(base: [String: Any], chunks: [[String]], until: [Int64?]? = nil) -> [[String: Any]] {
        chunks.enumerated().map { index, authors in
            var filter = base
            filter["authors"] = authors
            if let until, index < until.count, let value = until[index] { filter["until"] = value }
            return filter
        }
    }
}

/// What one chunk's answer means for the next request to that relay.
enum FeedChunkNext: Equatable {
    /// Ask again with this `until`.
    case until(Int64)
    /// Nothing older is left on this relay for this chunk.
    case done

    /// - Parameters:
    ///   - count: notes the relay returned for the chunk.
    ///   - oldest: the oldest of them.
    ///   - since / until: the window asked (`since` 0 = no lower bound).
    /// A full answer (count reached the limit) may have more between `since`
    /// and its oldest note: the next ask starts there, from **this relay's
    /// own** oldest note, not the oldest note on screen. That shared cursor
    /// skipped hundreds of notes per capped relay. A short answer covered the
    /// whole window, so the next one starts below `since`.
    static func after(count: Int, limit: Int, oldest: Int64?, since: Int64, until: Int64?) -> FeedChunkNext {
        if count >= limit, let oldest {
            // Inclusive, so notes sharing the oldest second come too (the
            // feed drops the repeats). More than `limit` in one second would
            // loop: step past it.
            if let until, oldest >= until { return until > since ? .until(until - 1) : .done }
            return .until(oldest)
        }
        return since > 0 ? .until(since - 1) : .done
    }
}

/// The per-relay, per-chunk bookkeeping behind Following's paging. Opened
/// when a REQ goes out (main), fed each note as it arrives and closed on its
/// EOSE (processing queue), hence the lock.
final class FeedChunkWindows: @unchecked Sendable {
    enum Kind: Equatable {
        /// The first page (since a week ago): sets the scroll-back cursors.
        case first
        /// An older page: moves the cursors on.
        case page
        /// The REQ on reopen (since the newest note held): its full chunks
        /// leave a gap above what is on screen, filled by `gap` rounds.
        case resume
        case gap(round: Int)
    }

    /// Gap rounds after a capped resume, per chunk: 4 x 500 notes for 100
    /// people is far past what a phone shows on reopen.
    static let maxGapRounds = 4

    /// A gap still to fill: ask `chunk` again between `since` and `until`.
    struct GapAsk: Equatable {
        var chunk: Int
        var since: Int64
        var until: Int64
        var round: Int
    }

    private struct Window {
        var kind: Kind
        var chunkOf: [String: Int]
        var chunks: [Int]
        var limit: Int
        var since: Int64
        var until: [Int: Int64]
        var counts: [Int: Int] = [:]
        var oldest: [Int: Int64] = [:]
    }

    private struct Cursors {
        var chunks: [[String]]
        var next: [Int: FeedChunkNext] = [:]
    }

    private let lock = NSLock()
    private var windows: [String: Window] = [:]
    private var cursors: [String: Cursors] = [:]

    /// Keyed by the full client key: a page client (`page-<url>`) gets the
    /// same sub id as the relay's primary REQ, and sharing one key let a page
    /// replace a resume window in flight and the resume's EOSE close it, so
    /// every chunk went `.done` (Tron, #3466). Cursors stay per relay.
    private static func windowKey(_ client: String, _ subId: String) -> String { client + "\u{1}" + subId }

    /// Page clients are keyed `page-<url>`; cursors belong to the relay.
    static func relayKey(_ key: String) -> String {
        key.hasPrefix("page-") ? String(key.dropFirst(5)) : key
    }

    /// - Parameters:
    ///   - chunks: the relay's full chunk list (`FeedAuthorChunks.chunks`).
    ///   - asked: which of them this REQ asks, with each one's `until`
    ///     (nil = none). Nil asks all of them without an `until`.
    func open(relay client: String, subId: String, kind: Kind, chunks: [[String]],
              asked: [Int: Int64?]? = nil, limit: Int, since: Int64) {
        let relay = Self.relayKey(client)
        let indices = asked.map { Array($0.keys).sorted() } ?? Array(chunks.indices)
        var chunkOf: [String: Int] = [:]
        for i in indices where i < chunks.count {
            for author in chunks[i] { chunkOf[author] = i }
        }
        var until: [Int: Int64] = [:]
        for (i, value) in asked ?? [:] { if let value { until[i] = value } }
        lock.lock()
        defer { lock.unlock() }
        windows[Self.windowKey(client, subId)] = Window(kind: kind, chunkOf: chunkOf, chunks: indices,
                                                       limit: limit, since: since, until: until)
        // A first page starts over. An older page with a different follow
        // set splits differently, so the old cursors mean nothing. A resume
        // or gap round leaves the scroll-back cursors alone.
        switch kind {
        case .first: cursors[relay] = Cursors(chunks: chunks)
        case .page where cursors[relay]?.chunks != chunks: cursors[relay] = Cursors(chunks: chunks)
        default: break
        }
    }

    func record(relay: String, subId: String, author: String, createdAt: Int64) {
        let key = Self.windowKey(relay, subId)
        lock.lock()
        defer { lock.unlock() }
        guard var window = windows[key], let chunk = window.chunkOf[author] else { return }
        window.counts[chunk, default: 0] += 1
        if createdAt < (window.oldest[chunk] ?? .max) { window.oldest[chunk] = createdAt }
        windows[key] = window
    }

    /// The window's EOSE. Moves the scroll-back cursors (first and older
    /// pages) and returns the gaps a capped resume or gap round left, for the
    /// next gap round. A window closed without its EOSE (CLOSED, a timeout)
    /// passes `answered: false` and moves nothing.
    @discardableResult
    func close(relay client: String, subId: String, answered: Bool = true) -> [GapAsk] {
        let relay = Self.relayKey(client)
        lock.lock()
        defer { lock.unlock() }
        guard let window = windows.removeValue(forKey: Self.windowKey(client, subId)), answered else { return [] }
        var gaps: [GapAsk] = []
        for chunk in window.chunks {
            let next = FeedChunkNext.after(count: window.counts[chunk] ?? 0, limit: window.limit,
                                           oldest: window.oldest[chunk], since: window.since,
                                           until: window.until[chunk])
            switch window.kind {
            case .first, .page:
                cursors[relay]?.next[chunk] = next
            case .resume, .gap:
                let round: Int
                if case .gap(let r) = window.kind { round = r + 1 } else { round = 1 }
                let full = (window.counts[chunk] ?? 0) >= window.limit
                if full, round <= Self.maxGapRounds, case .until(let until) = next, until >= window.since {
                    gaps.append(GapAsk(chunk: chunk, since: window.since, until: until, round: round))
                }
            }
        }
        return gaps
    }

    /// Each chunk's `until` for the next older page of `relay`: its own
    /// cursor when known, else `fallback` (just older than the oldest note
    /// shown). Nil for a chunk this relay has nothing older for.
    func pageUntils(relay: String, chunks: [[String]], fallback: Int64) -> [Int64?] {
        let relay = Self.relayKey(relay)
        lock.lock()
        defer { lock.unlock() }
        guard let known = cursors[relay], known.chunks == chunks else {
            return chunks.map { _ in fallback }
        }
        return chunks.indices.map { i in
            switch known.next[i] {
            case .until(let until): return until
            case .done: return nil
            case nil: return fallback
            }
        }
    }

    /// A new feed (tab, account or follow-set reload): nothing carries over.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        windows.removeAll()
        cursors.removeAll()
    }

    /// How long a refusing relay is planned around before it is tried
    /// again. A Mac runs for days; one reply must not drop a relay that long.
    static let refusalTTL: TimeInterval = 30 * 60

    /// Whether a CLOSED from a follow's relay means it will not serve the
    /// feed at all (kind not allowed, restricted, paid, auth, blocked),
    /// rather than "not now". Only those reasons count: a rate limit, an
    /// internal error or anything else unknown is not a refusal, or one bad
    /// reply would drop the relay (Tron, #3466).
    static func isRefusal(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        let transient = ["rate-limit", "rate limit", "too fast", "slow down",
                         "timeout", "timed out", "shutting down", "try again", "busy"]
        guard !transient.contains(where: { lower.contains($0) }) else { return false }
        let refusals = ["restricted:", "auth-required:", "blocked:", "not allowed", "unsupported",
                        "paid", "payment", "subscription required", "whitelist", "allowlist",
                        "members only", "forbidden", "unauthorized"]
        return refusals.contains { lower.contains($0) }
    }
}
