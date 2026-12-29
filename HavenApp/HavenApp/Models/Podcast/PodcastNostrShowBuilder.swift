import Foundation

/// One Nostr show (NIP-F4 10154 + 54, or podstr 30054) built from that key's
/// own events, for a show the user subscribed to. Discovery judges people by
/// the WoT gate; a show you subscribed to is shown because you chose it.
enum PodcastNostrShowBuilder {
    /// What a reload shows. When the 10154 didn't come back (offline, or its
    /// relay is down) the copy already here keeps its details, and its
    /// episodes too when none came.
    static func reloaded(_ old: DiscoveredNostrShow?, _ new: DiscoveredNostrShow, readDetails: Bool) -> DiscoveredNostrShow {
        guard !readDetails, var kept = old else { return new }
        if !new.episodes.isEmpty { kept.episodes = new.episodes }
        return kept
    }

    /// `events` may carry the hosts' 10064/10164 lists; a 10154 `p` host
    /// is verified only when its own newest list names the show.
    static func show(pubkey: String, events: [PodcastDiscoveryEvent]) -> DiscoveredNostrShow {
        let key = pubkey.lowercased()
        var claims = PodcastHostClaims()
        claims.ingest(events)
        var show = DiscoveredNostrShow(pubkey: key)
        let own = events.filter { $0.pubkey.lowercased() == key }
        if let meta = own.filter({ $0.kind == PodcastDiscoveryKind.nativeShow })
            .max(by: { $0.createdAt < $1.createdAt }) {
            show.title = meta.value("title") ?? meta.value("name")
            show.summary = meta.value("description") ?? (meta.content.isEmpty ? nil : meta.content)
            show.imageURL = meta.value("image")
            show.website = meta.value("website")
            show.guid = PodcastID.all(inTags: meta.tags).compactMap { if case .show(let g) = $0.id { return g } else { return nil } }.first
            (show.hosts, show.claimedHosts) = claims.split(hosts: PodcastDiscoveryIndex.hosts(meta), show: key)
        }
        // podstr episodes are replaceable: newest per `d`. NIP-F4 episodes
        // are not, so an edit is a new 54 with the same item guid: newest
        // per guid, by id when there is none.
        var podstr: [String: PodcastDiscoveryEvent] = [:]
        var native: [String: PodcastDiscoveryEvent] = [:]
        for e in own {
            switch e.kind {
            case PodcastDiscoveryKind.nativeEpisode:
                guard e.firstTag("audio") != nil else { continue }
                let k = PodcastDiscoveryIndex.itemGUID(e).map { "guid:" + $0 } ?? "id:" + e.id
                if let old = native[k], old.createdAt > e.createdAt || (old.createdAt == e.createdAt && old.id <= e.id) { continue }
                native[k] = e
            case PodcastDiscoveryKind.podstrEpisode:
                let d = e.value("d") ?? ""
                if let old = podstr[d], old.createdAt >= e.createdAt { continue }
                podstr[d] = e
            default: continue
            }
        }
        show.episodes += native.values.compactMap(PodcastDiscoveryIndex.episode)
        show.episodes += podstr.values.compactMap(PodcastDiscoveryIndex.episode)
        show.episodes.sort { $0.published > $1.published }
        return show
    }
}
