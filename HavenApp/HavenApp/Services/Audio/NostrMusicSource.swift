import Foundation

/// Songs your follows posted on Nostr (Audio plan B3): kinds 36787 and
/// 31337, read from each author's own relays (`NostrMusicRelayPlan`), shown
/// only for authors inside your web and not blocked or muted (`WebGate`).
/// No per-author cap (Logen 2026-12-01). Songs Wavlake's own catalog already
/// shows are dropped by track id, so a song shows once.
@MainActor
final class NostrMusicSource: ObservableObject {
    static let shared = NostrMusicSource()

    @Published private(set) var tracks: [NostrTrack] = []
    @Published private(set) var isLoading = false

    /// Most songs one relay is asked for; newest first.
    static let perRelayLimit = 500
    /// Authors per REQ: some relays refuse long author lists.
    static let authorsPerRequest = 300
    /// A load for the same account and follows is reused for this long.
    static let freshFor: TimeInterval = 10 * 60

    private var loadedKey: String?
    private var loadedAt = Date.distantPast
    private var received: [NostrTrack] = []
    private var generation = 0

    /// Loads (or reuses) the songs for the active account's follows.
    func load(force: Bool = false) async {
        let feed = FeedService.shared
        let nostr = NostrService.shared
        let follows = feed.followedPubkeys
        let key = nostr.activeHexPubkey + ":" + String(follows.count) + ":" + (follows.first ?? "")
        if !force, key == loadedKey, Date().timeIntervalSince(loadedAt) < Self.freshFor { return }
        if key != loadedKey { tracks = []; received = [] }
        loadedKey = key
        loadedAt = Date()
        generation += 1
        let thisLoad = generation
        let gate = feed.feedGate
        let authors = follows.filter { WebGate.judge(WebGate.Subject(signer: $0), in: gate) == .inside }
        guard !authors.isEmpty else { tracks = []; return }
        feed.requestRelayLists(for: Set(authors))
        let plan = NostrMusicRelayPlan.plan(
            authors: authors, writeRelays: nostr.outboxRelays,
            readRelays: ConfigService.shared.config.readRelays, unreachableRelays: feed.downRelayKeys)
        isLoading = true
        let events = await Self.fetch(plan: plan)
        guard thisLoad == generation else { return }
        isLoading = false
        let parsed = events.compactMap { event in
            NostrTrack.parse(kind: event.kind, eventId: event.id, pubkey: event.pubkey,
                             createdAt: Int(event.created_at), tags: event.tags, content: event.content)
        }
        if parsed.isEmpty, !tracks.isEmpty { return }   // nothing answered: keep what is shown
        received = parsed
        refresh()
    }

    /// Re-applies the gate and the Wavlake dedupe to what was received, e.g.
    /// after a block or once Wavlake's listings load.
    func refresh() {
        let gate = FeedService.shared.feedGate
        let shown = received.filter { track in
            WebGate.judge(.note(id: track.eventId, author: track.pubkey, content: track.title,
                                tags: []), in: gate) == .inside
        }
        tracks = NostrTrack.removingWavlake(NostrTrack.latest(shown), ids: MusicFeedState.shared.loadedTrackIds)
    }

    private static func fetch(plan: [String: [String]]) async -> [NostrEvent] {
        await withTaskGroup(of: [NostrEvent].self) { group in
            for (relay, authors) in plan {
                for start in stride(from: 0, to: authors.count, by: authorsPerRequest) {
                    let chunk = Array(authors[start..<min(start + authorsPerRequest, authors.count)])
                    group.addTask {
                        await NostrService.shared.fetchEvents(
                            filter: ["kinds": NostrTrack.kinds, "authors": chunk, "limit": perRelayLimit],
                            from: [relay], timeout: 8)
                    }
                }
            }
            var all: [String: NostrEvent] = [:]
            for await batch in group { for event in batch { all[event.id] = event } }
            return Array(all.values)
        }
    }
}

extension PlayerTrack {
    /// The player id of a Nostr song.
    static func nostrID(_ track: NostrTrack) -> String { "nostr:" + track.address }

    /// A Nostr song in the player: its address is its id and source.
    init(_ track: NostrTrack, artistName: String?) {
        self.init(id: Self.nostrID(track), title: track.title,
                  artist: track.artist ?? artistName ?? "Nostr",
                  artworkURL: track.artworkURL, audioURL: track.audioURL, duration: track.duration,
                  albumTitle: track.album, pageURL: track.pageURL,
                  source: .nostrTrack(address: track.address))
    }
}

extension MusicFeedState {
    /// Every Wavlake track id the Music tab has loaded, for the Nostr dedupe.
    var loadedTrackIds: Set<String> {
        Set(listings.values.flatMap { $0.tracks.map { $0.id.lowercased() } })
    }
}
