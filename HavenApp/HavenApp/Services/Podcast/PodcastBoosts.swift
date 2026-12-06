import Foundation

/// One boost a person sent an episode or show, read from a NIP-57 zap
/// receipt (kind 9735) with NIP-73 `i` tags, as Fountain and other podcast
/// apps write them
/// (RESEARCH/NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md §1).
///
/// The receipt is signed by the app's LNURL server, so its `P` tag is only
/// that server's claim. A receipt counts only when the zap request inside
/// it (`description`, kind 9734) parses, is signed by the person `P` names,
/// and names the same episode or show. Without that, one server key could
/// list any follow as a booster.
struct PodcastBoostReceipt: Hashable, Sendable {
    var id: String
    /// Who boosted: the zap request's signer.
    var booster: String
    /// What the booster signed for, in sats (the request's `amount` is in
    /// millisats). 0 when neither the request nor the receipt says.
    var sats: Int64
    var createdAt: Int64
    var episode: PodcastID?
    var show: PodcastID?
    /// A web page for it, from the `i` tag (usually fountain.fm).
    var hint: String?

    static let receiptKind = 9735
    static let requestKind = 9734

    /// Reads a receipt. `verify` checks a zap request's id and signature,
    /// given as the canonical JSON `GlobeArcs.canonicalRequest` builds.
    init?(_ e: PodcastDiscoveryEvent, verify: (String) -> Bool) {
        guard e.kind == Self.receiptKind,
              let description = e.value("description"),
              let data = description.data(using: .utf8),
              let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              request["kind"] as? Int == Self.requestKind,
              let signer = request["pubkey"] as? String,
              PodcastDiscoveryIndex.isHexKey(signer),
              let requestTags = request["tags"] as? [[String]] else { return nil }
        // The receipt's `P` must be the request's signer.
        let claimed = e.tags.filter { $0.count >= 2 && $0[0] == "P" }.map { $0[1].lowercased() }
        guard claimed == [signer] else { return nil }
        // A boost you pay to yourself says nothing about the show.
        let recipients = requestTags.filter { $0.count >= 2 && $0[0] == "p" }.map { $0[1].lowercased() }
        guard !recipients.contains(signer) else { return nil }
        // What it is about is what the booster signed. A receipt that adds
        // or swaps IDs is not that booster's.
        let signedIDs = PodcastID.all(inTags: requestTags)
        let receiptIDs = PodcastID.all(inTags: e.tags)
        guard !signedIDs.isEmpty,
              receiptIDs.isEmpty || Set(receiptIDs.map(\.id)) == Set(signedIDs.map(\.id)) else { return nil }
        let episode = signedIDs.first { if case .episode = $0.id { return true }; return false }
        let show = signedIDs.first { if case .show = $0.id { return true }; return false }
        guard episode != nil || show != nil else { return nil }
        // Last, as the one costly check.
        guard let canonical = GlobeArcs.canonicalRequest(request), verify(canonical) else { return nil }

        func msats(_ tags: [[String]]) -> Int64? {
            tags.first { $0.count >= 2 && $0[0] == "amount" }.flatMap { Int64($0[1]) }.flatMap { $0 >= 0 ? $0 : nil }
        }
        id = e.id
        booster = signer
        sats = (msats(requestTags) ?? msats(e.tags) ?? 0) / 1000
        createdAt = e.createdAt
        self.episode = episode?.id
        self.show = show?.id
        hint = episode?.hint ?? show?.hint
    }
}

/// An episode (or a show, when that is all a boost named) the people you
/// follow boosted: the "Boosted by people you follow" row.
struct PodcastBoost: Hashable, Codable, Sendable, Identifiable {
    /// The episode's ID, or the show's when no episode was named.
    var podcastID: PodcastID
    var showID: PodcastID?
    var hint: String?
    /// Boosters, newest first, each once.
    var people: [String] = []
    var sats: Int64 = 0
    var latest: Int64 = 0
    var id: String { podcastID.value }

    /// "Boosted by Henrik", or "Boosted by Henrik + 2" with more than one
    /// (Logen 2026-12-06).
    static func line(firstName: String, count: Int) -> String {
        count <= 1 ? "Boosted by \(firstName)" : "Boosted by \(firstName) + \(count - 1)"
    }
}

enum PodcastBoosts {
    /// Boosts count for this long (plan §5.3: the row is what is hot with
    /// your people now).
    static let window: Int64 = 30 * 24 * 60 * 60

    /// The row: receipts and Fountain-style notes (kind 1 with NIP-73 `i`
    /// tags, already spam-filtered by the index) from people `isFollow`
    /// accepts, within `window` of `now`. One item per episode, or per show
    /// when a boost named no episode. Sats come only from receipts; a note
    /// with no receipt still counts its author. Most people first, then
    /// most sats, then newest.
    static func build(receipts: [PodcastBoostReceipt], notes: [PodcastDiscoveryEvent],
                      now: Int64, isFollow: (String) -> Bool) -> [PodcastBoost] {
        let since = now - window
        var rows: [String: PodcastBoost] = [:]
        var stamps: [String: [String: Int64]] = [:]

        func add(person: String, at time: Int64, sats: Int64, episode: PodcastID?, show: PodcastID?, hint: String?) {
            let person = person.lowercased()
            guard time >= since, isFollow(person), let key = episode ?? show else { return }
            if case .episode(let g) = key, PodcastSpamFilter.isFakeGUID(g) { return }
            var row = rows[key.value] ?? PodcastBoost(podcastID: key)
            if row.showID == nil, episode != nil { row.showID = show }
            if row.hint == nil { row.hint = hint }
            row.sats += sats
            row.latest = max(row.latest, time)
            stamps[key.value, default: [:]][person] = max(stamps[key.value]?[person] ?? 0, time)
            rows[key.value] = row
        }

        for r in receipts {
            add(person: r.booster, at: r.createdAt, sats: r.sats, episode: r.episode, show: r.show, hint: r.hint)
        }
        for n in notes where n.kind == PodcastDiscoveryKind.note {
            let ids = PodcastID.all(inTags: n.tags)
            let show = ids.first { if case .show = $0.id { return true }; return false }
            let episodes = ids.filter { if case .episode = $0.id { return true }; return false }
            if episodes.isEmpty {
                if let show { add(person: n.pubkey, at: n.createdAt, sats: 0, episode: nil, show: show.id, hint: show.hint) }
            } else {
                for ep in episodes {
                    add(person: n.pubkey, at: n.createdAt, sats: 0, episode: ep.id, show: show?.id, hint: ep.hint ?? show?.hint)
                }
            }
        }

        for (key, people) in stamps {
            rows[key]?.people = people.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        }
        return rows.values.sorted {
            if $0.people.count != $1.people.count { return $0.people.count > $1.people.count }
            if $0.sats != $1.sats { return $0.sats > $1.sats }
            if $0.latest != $1.latest { return $0.latest > $1.latest }
            return $0.id < $1.id
        }
    }
}

/// What a boost opens: an episode we can play, a show page, or only the
/// link its tag gave (opened in the browser, and only when tapped).
enum PodcastBoostTarget: Equatable {
    case episode(feedURL: String, episode: PodcastEpisode, feed: PodcastFeed)
    case show(feedURL: String, feed: PodcastFeed)
    case nostrEpisode(NostrPodcastEpisode, DiscoveredNostrShow)
    case unresolved

    /// Finds a boost in feeds already on the device (subscriptions,
    /// discovered feeds: whatever `feeds` holds, keyed by URL) and Nostr
    /// shows discovery found. No directory and no fetch (plan §4b.5 T1).
    static func resolve(_ boost: PodcastBoost, feeds: [String: PodcastFeed],
                        nostrShows: [DiscoveredNostrShow]) -> PodcastBoostTarget {
        let showGUID: String? = {
            if case .show(let g) = boost.podcastID { return g }
            return boost.showID?.guid
        }()
        let itemGUID: String? = {
            if case .episode(let g) = boost.podcastID { return g }
            return nil
        }()
        // Stable order, so the same boost always lands on the same feed.
        let ordered = feeds.sorted { $0.key < $1.key }
        if let itemGUID {
            for show in nostrShows {
                if let ep = show.episodes.first(where: { $0.podcastIDs.contains(.episode(itemGUID)) }) {
                    return .nostrEpisode(ep, show)
                }
            }
            // The show's own feed first; an item GUID alone may repeat
            // across feeds that copy each other.
            let candidates = ordered.filter { showGUID == nil || $0.value.guid == showGUID }
                + ordered.filter { showGUID != nil && $0.value.guid != showGUID }
            for (url, feed) in candidates {
                if let ep = feed.episodes.first(where: { $0.guid == itemGUID && !$0.isBlocked && $0.audioURL != nil }),
                   !feed.isBlocked {
                    return .episode(feedURL: url, episode: ep, feed: feed)
                }
            }
        }
        if let showGUID, let (url, feed) = ordered.first(where: { $0.value.guid == showGUID && !$0.value.isBlocked }) {
            return .show(feedURL: url, feed: feed)
        }
        return .unresolved
    }
}
