import Foundation

/// What your follows are listening to now (gruuv fit item 5): their kind
/// 30315 `d` music statuses from the last six hours, read from each
/// author's own relays (`NostrMusicRelayPlan`), only for authors inside
/// your web and not blocked or muted.
@MainActor
final class NostrNowPlayingSource: ObservableObject {
    static let shared = NostrNowPlayingSource()

    @Published private(set) var playing: [NostrNowPlaying] = []

    /// Statuses change often: read again after this long.
    static let freshFor: TimeInterval = 2 * 60
    static let authorsPerRequest = 300

    private var loadedKey: String?
    private var loadedAt = Date.distantPast
    private var received: [NostrNowPlaying] = []

    func load(force: Bool = false) async {
        let feed = FeedService.shared
        let nostr = NostrService.shared
        let follows = feed.followedPubkeys
        let key = nostr.activeHexPubkey + ":" + String(follows.count) + ":" + (follows.first ?? "")
        if !force, key == loadedKey, Date().timeIntervalSince(loadedAt) < Self.freshFor { return }
        if key != loadedKey { playing = []; received = [] }
        loadedKey = key
        loadedAt = Date()
        let authors = follows.filter { WebGate.judge(WebGate.Subject(signer: $0), in: feed.feedGate) == .inside }
        guard !authors.isEmpty else { playing = []; return }
        let plan = NostrMusicRelayPlan.plan(
            authors: authors, writeRelays: nostr.outboxRelays,
            readRelays: ConfigService.shared.config.readRelays, unreachableRelays: feed.downRelayKeys)
        let since = Int(Date().timeIntervalSince1970) - NostrNowPlaying.window
        let per = Self.authorsPerRequest
        let events = await withTaskGroup(of: [NostrEvent].self) { group in
            for (relay, pks) in plan {
                for start in stride(from: 0, to: pks.count, by: per) {
                    let chunk = Array(pks[start..<min(start + per, pks.count)])
                    group.addTask {
                        await NostrService.shared.fetchEvents(
                            filter: ["kinds": [NostrNowPlaying.kind], "authors": chunk, "#d": ["music"], "since": since],
                            from: [relay], timeout: 6)
                    }
                }
            }
            var all: [NostrEvent] = []
            for await batch in group { all += batch }
            return all
        }
        guard key == loadedKey else { return }
        let wanted = Set(authors)
        received = events.filter { wanted.contains($0.pubkey.lowercased()) }.compactMap {
            NostrNowPlaying.parse(kind: $0.kind, eventId: $0.id, pubkey: $0.pubkey,
                                  createdAt: Int($0.created_at), tags: $0.tags, content: $0.content)
        }
        refresh()
    }

    /// Re-applies expiry, blocks and mutes to what was received.
    func refresh() {
        let gate = FeedService.shared.feedGate
        playing = NostrNowPlaying.current(received, now: Int(Date().timeIntervalSince1970)).filter {
            WebGate.judge(.note(id: $0.eventId, author: $0.pubkey, content: $0.text, tags: []), in: gate) == .inside
        }
    }
}
