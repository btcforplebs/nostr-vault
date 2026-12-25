import Foundation

/// The active account's own songs (kind 36787) for the Audio sheet's Yours
/// list: read from this device's Vault, the account's own list relays and a
/// few read relays. Edits re-publish with the same `d`; Remove sends a
/// kind 5 naming the event and its address. Android twin to be
/// `service/audio/OwnAudioLibrary.kt`.
@MainActor
final class OwnAudioLibrary: ObservableObject {
    static let shared = OwnAudioLibrary()

    @Published private(set) var tracks: [NostrTrack] = []
    @Published private(set) var isLoading = false
    /// Addresses removed here this session, hidden until a relay drops them.
    @Published private(set) var removed: Set<String> = []
    /// Raw tags per address, for an edit that keeps everything we don't write.
    private(set) var tags: [String: [[String]]] = [:]
    /// And each one's text (lyrics or notes).
    private var texts: [String: String] = [:]
    private var account = ""

    var owner: String { ConfigService.shared.activeAccountHexPubkey.lowercased() }

    var items: [OwnAudioGrouping.Item] { OwnAudioGrouping.items(tracks, owner: owner, removed: removed) }

    func load() async {
        let hex = owner
        guard !hex.isEmpty else { tracks = []; return }
        if hex != account { tracks = []; tags = [:]; texts = [:]; removed = []; account = hex }
        isLoading = true
        defer { isLoading = false }
        let config = ConfigService.shared.config
        var seen = Set<String>()
        let relays = ([config.nostrURL] + NostrService.ownListRelays(for: hex) + Array(config.readRelays.prefix(3)))
            .filter { seen.insert($0).inserted }
        let events = await NostrService.shared.fetchEvents(
            filter: ["kinds": [MusicTrackBuilder.kind], "authors": [hex], "limit": 500],
            from: relays, includeLoopback: true)
        guard hex == owner else { return }
        ingest(events)
    }

    /// The newest copy of each of `songs` read so far, by `d`. One marked
    /// deleted elsewhere is included, so an edit doesn't bring it back.
    func songs(_ songs: [NostrTrack]) -> [String: AlbumSong] {
        var out: [String: AlbumSong] = [:]
        for s in songs {
            guard let tags = tags[s.address], let text = texts[s.address] else { continue }
            out[s.d] = AlbumSong(tags: tags, content: text)
        }
        return out
    }

    /// Adds events just published here, so Yours shows them before a reload.
    func ingest(_ events: [NostrEvent]) {
        var all = tracks
        for e in events {
            guard let t = NostrTrack.parse(kind: e.kind, eventId: e.id, pubkey: e.pubkey, createdAt: Int(e.created_at),
                                           tags: e.tags, content: e.content) else { continue }
            if let have = all.first(where: { $0.address == t.address }), have.createdAt > t.createdAt { continue }
            all.removeAll { $0.address == t.address }
            all.append(t)
            tags[t.address] = e.tags
            texts[t.address] = e.content
            removed.remove(t.address)
        }
        tracks = NostrTrack.latest(all)
    }

    /// Asks relays to delete these songs (one kind 5) and hides them here.
    func remove(_ songs: [NostrTrack]) async throws {
        guard !songs.isEmpty else { return }
        var request: [[String]] = []
        for s in songs { request += OwnAudioGrouping.deletionTags(s).filter { $0.first != "k" } }
        request.append(["k", String(MusicTrackBuilder.kind)])
        let lock = ModePostPublisher.lockAccount(configService: .shared)
        guard lock.hex.lowercased() == owner else { throw PodcastPublisher.PublishError.show(.accountChanged) }
        try await ModePostPublisher.publish(kind: 5, content: "", tags: request, nostrService: .shared, lockedTo: lock)
        removed.formUnion(songs.map(\.address))
        NostrMusicSource.shared.hide(addresses: songs.map(\.address))
    }

    /// Signs and sends song templates as the owner, in order. Stops at the
    /// first one that fails or that no relay takes, and returns what went out.
    func publish(_ templates: [AudioEventTemplate]) async -> (sent: [NostrEvent], failed: Bool) {
        let lock = ModePostPublisher.lockAccount(configService: .shared)
        var sent: [NostrEvent] = []
        for t in templates {
            do {
                let ok = ShowKeyRelayOK(relays: ConfigService.shared.config.writeRelays)
                let event = try await ModePostPublisher.publish(kind: t.kind, content: t.content, tags: t.tags,
                                                                nostrService: .shared, lockedTo: lock, onRelayResult: ok.record)
                guard await ok.outcome() == .accepted else { throw PodcastPublisher.PublishError.notTaken }
                sent.append(event)
            } catch {
                ingest(sent)
                NostrMusicSource.shared.insertPublished(sent)
                return (sent, true)
            }
        }
        ingest(sent)
        NostrMusicSource.shared.insertPublished(sent)
        return (sent, false)
    }
}
