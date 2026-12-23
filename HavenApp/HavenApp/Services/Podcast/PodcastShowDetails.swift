import Foundation

/// Reads one of your shows before it is edited: its newest 10154 and, for a
/// show with its own key, that key's kind 0, straight from the relays. The
/// form edits these events (`PodcastShowOriginal`), so nothing the form
/// doesn't show is lost.
@MainActor
enum PodcastShowDetails {
    static func load(show: String, owner: String, nostr: NostrService = .shared) async -> PodcastShowOriginal? {
        let key = show.lowercased()
        let read = ConfigService.shared.config.readRelays
        let meta = await nostr.lookupNewestReplaceable(kind: PodcastDiscoveryKind.nativeShow, for: key, alsoAsk: read)
        guard let event = meta.event else { return nil }
        var profile: PodcastShowOriginal.Profile?
        if !ShowPublishFlow.isAsMe(show: key, owner: owner) {
            let found = await nostr.lookupNewestReplaceable(kind: 0, for: key, alsoAsk: read)
            profile = found.event.map { .init(content: $0.content, tags: $0.tags) }
        }
        return PodcastShowOriginal(tags: event.tags, content: event.content, profile: profile)
    }
}
