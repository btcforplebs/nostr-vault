import Foundation

/// A Nostr show's own metadata and episodes, read from the user's read relays
/// and the show key's write relays. Used for a subscribed show discovery
/// didn't bring in, and to fill a show discovery found without episodes.
@MainActor
final class PodcastNostrShowLoader: ObservableObject {
    static let shared = PodcastNostrShowLoader()

    @Published private(set) var shows: [String: DiscoveredNostrShow] = [:]
    @Published private(set) var loading: Set<String> = []
    private var loadedAt: [String: Date] = [:]

    private init() {}

    /// Discovery's copy when it has episodes, else what was fetched here.
    func show(_ pubkey: String) -> DiscoveredNostrShow? {
        let key = pubkey.lowercased()
        if let found = PodcastDiscovery.shared.result.shows.first(where: { $0.pubkey == key }),
           !found.episodes.isEmpty {
            return found
        }
        return shows[key]
    }

    func load(_ pubkey: String, force: Bool = false) async {
        let key = pubkey.lowercased()
        guard !loading.contains(key) else { return }
        if !force, let at = loadedAt[key], Date().timeIntervalSince(at) < PodcastFeedLoader.keepFor { return }
        loading.insert(key)
        defer { loading.remove(key) }
        let read = ConfigService.shared.config.readRelays
        FeedService.shared.requestRelayLists(for: [key])
        let relays = Array(Set(read + (NostrService.shared.outboxRelays[key] ?? [])))
        guard !relays.isEmpty else { return }
        let filter: [String: Any] = [
            "kinds": [PodcastDiscoveryKind.nativeShow, PodcastDiscoveryKind.nativeEpisode, PodcastDiscoveryKind.podstrEpisode],
            "authors": [key], "limit": 300,
        ]
        let events = await NostrService.shared.fetchEvents(filter: filter, from: relays).map {
            PodcastDiscoveryEvent(id: $0.id, pubkey: $0.pubkey, createdAt: $0.created_at,
                                  kind: $0.kind, tags: $0.tags, content: $0.content)
        }
        shows[key] = PodcastNostrShowBuilder.show(pubkey: key, events: events)
        loadedAt[key] = Date()
    }
}
