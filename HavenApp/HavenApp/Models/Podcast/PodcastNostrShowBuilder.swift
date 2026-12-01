import Foundation

/// One Nostr show (NIP-F4 10154 + 54, or podstr 30054) built from that key's
/// own events, for a show the user subscribed to. Discovery judges people by
/// the WoT gate; a show you subscribed to is shown because you chose it.
enum PodcastNostrShowBuilder {
    static func show(pubkey: String, events: [PodcastDiscoveryEvent]) -> DiscoveredNostrShow {
        let key = pubkey.lowercased()
        var show = DiscoveredNostrShow(pubkey: key)
        let own = events.filter { $0.pubkey.lowercased() == key }
        if let meta = own.filter({ $0.kind == PodcastDiscoveryKind.nativeShow })
            .max(by: { $0.createdAt < $1.createdAt }) {
            show.title = meta.value("title") ?? meta.value("name")
            show.summary = meta.value("description") ?? (meta.content.isEmpty ? nil : meta.content)
            show.imageURL = meta.value("image")
            show.website = meta.value("website")
            show.hosts = PodcastDiscoveryIndex.hosts(meta)
        }
        // podstr episodes are replaceable: newest per `d`.
        var podstr: [String: PodcastDiscoveryEvent] = [:]
        var seen = Set<String>()
        for e in own {
            switch e.kind {
            case PodcastDiscoveryKind.nativeEpisode:
                guard seen.insert(e.id).inserted, let ep = PodcastDiscoveryIndex.episode(e) else { continue }
                show.episodes.append(ep)
            case PodcastDiscoveryKind.podstrEpisode:
                let d = e.value("d") ?? ""
                if let old = podstr[d], old.createdAt >= e.createdAt { continue }
                podstr[d] = e
            default: continue
            }
        }
        show.episodes += podstr.values.compactMap(PodcastDiscoveryIndex.episode)
        show.episodes.sort { $0.published > $1.published }
        return show
    }
}
