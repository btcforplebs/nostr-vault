import Foundation
import Combine

/// Live streams feed (NIP-53, kind 30311).
///
/// Nothing here is cached to the device's own relay, deliberately: a stream is
/// only interesting while it is running, and a saved one is a gravestone. That
/// is not a hypothetical — of 632 unique stream events pulled from nos.lol,
/// relay.primal.net and relay.zap.stream on 2026-09-05, 478 were already ended
/// and only 26 were live with a URL anything could play.
@MainActor
final class LiveFeedService: ObservableObject {
    static let shared = LiveFeedService()

    /// Streams that are live and playable, newest first.
    @Published private(set) var streams: [LiveStream] = []
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var followSetIsEmpty = false
    /// Following by default. Global is filtered by the Web of Trust shield;
    /// Everyone (unfiltered) is behind the sensitive-content warning.
    @Published private(set) var scope: RecipeScope = .following
    /// Who Global let in on the last load; nil on Following.
    @Published private(set) var globalGate: LiveChat.GlobalGate?
    /// The owner picked a side. Until then, someone who follows nobody is
    /// opened on Global, since Following can only ever be empty for them.
    private var scopeChosen = false
    /// A relay said anything at all during this load, so an empty grid means
    /// nothing live, not no connection.
    private var relayAnswered = false

    private var clients: [WebSocketClient] = []
    private var cancellables = Set<AnyCancellable>()
    private var collected: [String: LiveStream] = [:]
    private var loadTimeout: Timer?

    /// Kept apart from `cancellables`, which every load clears.
    private var webChange: AnyCancellable?

    private init() {
        // Global's gate is your web, follows included, read once per load.
        // After a follow or unfollow the next visit loads again instead of
        // reusing a grid drawn from the old web.
        webChange = TrustPathService.webChanged.sink { [weak self] in
            self?.lastLoadedAt = nil
        }
    }

    func setScope(_ newScope: RecipeScope) {
        guard newScope != scope else { return }
        scopeChosen = true
        scope = newScope
        streams = []
        collected.removeAll()
        refresh()
    }

    /// Live streams are the one feed where stale is actively wrong — a stream
    /// that ended two minutes ago still says `live` in memory. So refetch,
    /// except right after a load: a quick look at another feed and back
    /// within a minute keeps the grid it just showed.
    func loadIfNeeded() {
        guard !isLoading else { return }
        if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < Self.reuseFor, !streams.isEmpty,
           lastLoadedAccount == FeedService.shared.currentSnapshotKey() { return }
        refresh()
    }

    private static let reuseFor: TimeInterval = 60
    private var lastLoadedAt: Date?
    /// The account the grid was loaded for; another account never reuses it.
    private var lastLoadedAccount: String?

    func refresh() {
        disconnect()
        collected.removeAll()
        loadFailed = false
        followSetIsEmpty = false
        relayAnswered = false
        globalGate = nil
        isLoading = true

        let feed = FeedService.shared
        if scope == .following, !scopeChosen, feed.followListIsKnown, feed.followedPubkeys.isEmpty {
            scope = .global
        }

        var filters: [[String: Any]] = [["kinds": [30311], "limit": 300]]
        var follows: Set<String>?
        if scope == .following {
            let followed = FeedService.shared.followedPubkeys
            guard !followed.isEmpty else {
                isLoading = false
                followSetIsEmpty = true
                return
            }
            // Asked twice: by author, and by `p` tag for streams a service
            // publishes on the host's behalf. The `p` half also returns
            // streams a followed pubkey is only a guest on, which `handle`
            // drops.
            filters = [
                ["kinds": [30311], "authors": followed, "limit": 300],
                ["kinds": [30311], "#p": followed, "limit": 300],
            ]
            follows = Set(followed)
        } else {
            // Global on the Web of Trust: same host check as Following, against
            // the trust graph. Streams are rare enough that the open REQ above
            // already covers them; no author-restricted second filter. With no
            // graph at all (follows nobody), everyone but adult streams.
            let gate = LiveChat.globalGate(trust: feed.globalTrustSet(),
                                           hasNoWebOfTrustYet: feed.hasNoWebOfTrustYet)
            globalGate = gate
            if case .trusted(let trust) = gate { follows = trust }
        }
        let hidesAdult = globalGate == .newAccount

        let relayURLs = Self.relayURLs
        guard !relayURLs.isEmpty else {
            isLoading = false
            loadFailed = true
            return
        }

        let subId = "live-\(UUID().uuidString.prefix(8))"
        let blocked = ConfigService.shared.activeAccountBlockedHexPubkeys

        for url in relayURLs {
            let client = WebSocketClient()
            client.isTemporary = true
            clients.append(client)

            client.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { [weak self] message in
                    self?.handle(message: message, blocked: blocked, follows: follows, hidesAdult: hidesAdult)
                }
                .store(in: &cancellables)

            client.connect(url: url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                var req: [Any] = ["REQ", subId]
                req.append(contentsOf: filters)
                if let data = try? JSONSerialization.data(withJSONObject: req),
                   let text = String(data: data, encoding: .utf8) {
                    client.send(text: text)
                }
            }
        }

        loadTimeout?.invalidate()
        loadTimeout = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.finishLoading() }
        }
    }

    func disconnect() {
        loadTimeout?.invalidate()
        loadTimeout = nil
        cancellables.removeAll()
        clients.forEach { $0.disconnect() }
        clients.removeAll()
    }

    /// Drops a stream from the grid without a refetch — used when the owner
    /// blocks its host from the player.
    func removeStreams(byHost pubkey: String) {
        collected = collected.filter { $0.value.hostPubkey != pubkey }
        streams = streams.filter { $0.hostPubkey != pubkey }
    }

    /// zap.stream is where most live events are published and is worth asking
    /// even when the owner has not configured it, since this feed is
    /// external-only by design.
    static var relayURLs: [URL] {
        var strings = ConfigService.shared.config.readRelays
        if !strings.contains(LiveChat.streamRelay) { strings.append(LiveChat.streamRelay) }
        return strings.compactMap { URL(string: $0) }
    }

    // MARK: - Private

    private func handle(message: String, blocked: Set<String>, follows: Set<String>?, hidesAdult: Bool) {
        guard let data = message.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let type = json.first as? String else { return }
        relayAnswered = true

        if type == "EOSE" { publish(); return }

        guard type == "EVENT", json.count >= 3,
              let event = json[2] as? [String: Any],
              let id = event["id"] as? String,
              let pubkey = event["pubkey"] as? String,
              let createdAt = event["created_at"] as? Int64,
              let kind = event["kind"] as? Int,
              let tags = event["tags"] as? [[String]],
              kind == 30311,
              // Anyone can sign any created_at; an extreme one traps in the
              // on-air math and sorts a stream above every real one.
              FeedEventTime.isSane(createdAt),
              !blocked.contains(pubkey)
        else { return }

        if let follows, !LiveChat.isFollowed(authorPubkey: pubkey, tags: tags, follows: follows) { return }
        if hidesAdult, LiveChat.isAdultStream(tags: tags) { return }
        guard let stream = LiveStream(id: id, pubkey: pubkey, createdAt: createdAt, tags: tags),
              // A block on the streamer has to reach their service-published streams too.
              !blocked.contains(stream.hostPubkey)
        else { return }

        // Addressable: the newest event for an address wins, which is how a
        // stream that has since ended replaces its own live announcement.
        if let existing = collected[stream.address], existing.createdAt >= stream.createdAt { return }
        collected[stream.address] = stream
        publish()
    }

    private func publish() {
        let now = Int64(Date().timeIntervalSince1970)
        streams = collected.values
            .filter { $0.isPlayableLive(at: now) }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.address > $1.address
            }
        if !streams.isEmpty {
            isLoading = false
            loadFailed = false
        }
    }

    private func finishLoading() {
        isLoading = false
        lastLoadedAt = Date()
        lastLoadedAccount = FeedService.shared.currentSnapshotKey()
        loadFailed = streams.isEmpty && !followSetIsEmpty && !relayAnswered
        disconnect()
    }
}
