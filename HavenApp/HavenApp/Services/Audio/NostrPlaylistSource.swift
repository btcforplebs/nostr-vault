import Foundation

/// Playlists your follows posted on Nostr (kind 34139, gruuv fit item 4),
/// read from each author's own relays like their songs
/// (`NostrMusicRelayPlan`), only for authors inside your web.
@MainActor
final class NostrPlaylistSource: ObservableObject {
    static let shared = NostrPlaylistSource()

    @Published private(set) var playlists: [NostrPlaylist] = []

    static let perRelayLimit = 200
    static let authorsPerRequest = 300

    private var loadedKey: String?
    private var loadedAt = Date.distantPast
    private var received: [NostrPlaylist] = []

    func load(force: Bool = false) async {
        let feed = FeedService.shared
        let nostr = NostrService.shared
        let follows = feed.followedPubkeys
        let key = nostr.activeHexPubkey + ":" + String(follows.count) + ":" + (follows.first ?? "")
        if !force, key == loadedKey, Date().timeIntervalSince(loadedAt) < NostrMusicSource.freshFor { return }
        if key != loadedKey { playlists = []; received = [] }
        loadedKey = key
        loadedAt = Date()
        let authors = follows.filter { WebGate.judge(WebGate.Subject(signer: $0), in: feed.feedGate) == .inside }
        guard !authors.isEmpty else { playlists = []; return }
        let plan = NostrMusicRelayPlan.plan(
            authors: authors, writeRelays: nostr.outboxRelays,
            readRelays: ConfigService.shared.config.readRelays, unreachableRelays: feed.downRelayKeys)
        let limit = Self.perRelayLimit
        let events = await withTaskGroup(of: [NostrEvent].self) { group in
            for (relay, pks) in plan {
                for start in stride(from: 0, to: pks.count, by: Self.authorsPerRequest) {
                    let chunk = Array(pks[start..<min(start + Self.authorsPerRequest, pks.count)])
                    group.addTask {
                        await NostrService.shared.fetchEvents(
                            filter: ["kinds": [NostrPlaylist.kind], "authors": chunk, "limit": limit],
                            from: [relay], timeout: 8)
                    }
                }
            }
            var all: [NostrEvent] = []
            for await batch in group { all += batch }
            return all
        }
        guard key == loadedKey else { return }
        let parsed = events.filter { Set(authors).contains($0.pubkey.lowercased()) }.compactMap {
            NostrPlaylist.parse(kind: $0.kind, eventId: $0.id, pubkey: $0.pubkey,
                                createdAt: Int($0.created_at), tags: $0.tags, content: $0.content)
        }
        if parsed.isEmpty, !playlists.isEmpty { return }
        received = parsed
        refresh()
    }

    /// Re-applies blocks and mutes to what was received.
    func refresh() {
        let gate = FeedService.shared.feedGate
        playlists = NostrPlaylist.latest(received).filter {
            WebGate.judge(.note(id: $0.eventId, author: $0.pubkey, content: $0.title, tags: []), in: gate) == .inside
        }
    }

    /// The playlist's songs in its order: the ones the Music tab already has,
    /// the rest asked for by author and `d` on your read relays.
    static func songs(of playlist: NostrPlaylist) async -> [NostrTrack] {
        var have = NostrMusicSource.shared.tracks
        let missing = playlist.missing(from: have)
        if !missing.isEmpty {
            let relays = ConfigService.shared.config.readRelays
            let events = await withTaskGroup(of: [NostrEvent].self) { group in
                for (author, ds) in missing {
                    group.addTask {
                        await NostrService.shared.fetchEvents(
                            filter: ["kinds": NostrTrack.kinds, "authors": [author], "#d": ds, "limit": ds.count * 2],
                            from: relays, timeout: 8)
                    }
                }
                var all: [NostrEvent] = []
                for await batch in group { all += batch }
                return all
            }
            let gate = FeedService.shared.feedGate
            have += NostrTrack.latest(events.compactMap {
                NostrTrack.parse(kind: $0.kind, eventId: $0.id, pubkey: $0.pubkey,
                                 createdAt: Int($0.created_at), tags: $0.tags, content: $0.content)
            }).filter {
                WebGate.judge(.note(id: $0.eventId, author: $0.pubkey, content: $0.title, tags: []), in: gate) == .inside
            }
        }
        return playlist.songs(in: have)
    }
}
