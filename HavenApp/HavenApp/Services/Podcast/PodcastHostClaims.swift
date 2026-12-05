import Foundation

/// The owner's side of a NIP-F4 host claim. A show's 10154 may name anyone
/// as `p` host; F4 says that "shouldn't be blindly trusted" and must be
/// checked against the host's own list of authored podcasts.
///
/// That list is written under kind 10064 (F4's example, NIP-51's table) and
/// 10164 (F4's prose, nostr-tools) until nips PR 2535 settles, so both are
/// read (RESEARCH/NV_AUDIO_HOSTING_F4_2026_12_05.md §1d). The newest event
/// across both kinds wins, so a removal written by an app that knows only
/// one kind still counts. Web twin `podcast-host-claims.js`, Android
/// `data/podcast/PodcastHostClaims.kt`.
struct PodcastHostClaims {
    private struct List {
        var createdAt: Int64
        var id: String
        var shows: Set<String>
    }

    /// Newest list per host, across both kinds.
    private var lists: [String: List] = [:]

    var isEmpty: Bool { lists.isEmpty }

    mutating func ingest(_ events: [PodcastDiscoveryEvent]) {
        for e in events { ingest(e) }
    }

    mutating func ingest(_ e: PodcastDiscoveryEvent) {
        guard PodcastDiscoveryKind.authoredPodcasts.contains(e.kind) else { return }
        let host = e.pubkey.lowercased()
        if let old = lists[host], old.createdAt > e.createdAt || (old.createdAt == e.createdAt && old.id <= e.id) {
            return
        }
        let shows = e.tags.compactMap { t -> String? in
            guard t.count >= 2, t[0] == "p" else { return nil }
            let k = t[1].lowercased()
            return PodcastDiscoveryIndex.isHexKey(k) ? k : nil
        }
        lists[host] = List(createdAt: e.createdAt, id: e.id, shows: Set(shows))
    }

    /// The shows `host`'s newest list names; nil when no list was read.
    func shows(host: String) -> Set<String>? {
        lists[host.lowercased()]?.shows
    }

    /// True when `host`'s newest authored-podcasts list names `show`.
    func verifies(host: String, show: String) -> Bool {
        lists[host.lowercased()]?.shows.contains(show.lowercased()) == true
    }

    /// A show's named hosts split into the ones whose own list backs the
    /// claim and the ones that only the show says host it.
    func split(hosts: [String], show: String) -> (verified: [String], claimed: [String]) {
        var verified: [String] = [], claimed: [String] = []
        for h in hosts {
            if verifies(host: h, show: show) { verified.append(h) } else { claimed.append(h) }
        }
        return (verified, claimed)
    }
}
