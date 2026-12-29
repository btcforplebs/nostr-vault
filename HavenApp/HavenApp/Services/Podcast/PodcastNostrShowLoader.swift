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
    /// Shows whose own 10154 was read here. The others in `shows` have no
    /// details yet: not published, or not readable right now.
    @Published private(set) var detailed: Set<String> = []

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

    /// The show's own details were read, here or by discovery.
    func hasDetails(_ pubkey: String) -> Bool {
        let key = pubkey.lowercased()
        return detailed.contains(key) || PodcastDiscovery.shared.result.shows.contains { $0.pubkey == key && $0.title != nil }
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
        var events = await NostrService.shared.fetchEvents(filter: filter, from: relays).map {
            PodcastDiscoveryEvent(id: $0.id, pubkey: $0.pubkey, createdAt: $0.created_at,
                                  kind: $0.kind, tags: $0.tags, content: $0.content)
        }
        // A 10154 host counts only when the host's own 10064/10164 lists it.
        let meta = events.filter { $0.kind == PodcastDiscoveryKind.nativeShow && $0.pubkey.lowercased() == key }
            .max { $0.createdAt < $1.createdAt }
        let hosts = PodcastDiscoveryIndex.hosts(meta)
        if !hosts.isEmpty {
            events += await PodcastDiscovery.fetchHostClaims(hosts, readRelays: read)
        }
        shows[key] = PodcastNostrShowBuilder.reloaded(shows[key], PodcastNostrShowBuilder.show(pubkey: key, events: events),
                                                      readDetails: meta != nil)
        if meta != nil { detailed.insert(key) }
        // Nothing came back: ask again next time instead of keeping "empty".
        if !events.isEmpty { loadedAt[key] = Date() }
    }
}
