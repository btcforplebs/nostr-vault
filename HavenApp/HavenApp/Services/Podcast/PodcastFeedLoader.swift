import Foundation

/// Fetches and parses one show's RSS feed on the device (no directory, no
/// proxy: Logen 2026-11-20). Held in memory for half an hour; one fetch in
/// flight per feed serves every row and page asking for it.
@MainActor
final class PodcastFeedLoader: ObservableObject {
    static let shared = PodcastFeedLoader()

    enum State: Equatable {
        case loading
        case loaded(PodcastFeed)
        case failed(String)
    }

    @Published private(set) var states: [String: State] = [:]
    /// Feeds a stranger's note picked (`publicOnly` loads) whose URL doesn't
    /// hash to the GUID they declare. Their `<podcast:guid>` is only the
    /// feed's own claim, so GUID lookups (`guidLookupFeeds`) skip them:
    /// otherwise any feed could pose as a real show for "Boosted by people
    /// you follow" and other boost notes (Tron, #3960). Kept by feed key.
    private(set) var claimedGUIDOnly: Set<String> = []
    /// Feeds first loaded `publicOnly` (someone else picked them). Every
    /// later load of one stays `publicOnly` (peer check, size cap, GUID
    /// mark) until you subscribe, so a show page reopened after `keepFor`
    /// doesn't refetch it unguarded (Tron, #3960 follow-up). By feed key.
    private var strangerPicked: Set<String> = []
    private var loadedAt: [String: Date] = [:]
    private var inFlight: [String: Task<Void, Never>] = [:]

    static let keepFor: TimeInterval = 30 * 60
    static let timeout: TimeInterval = 20
    /// The whole read of a feed a note picked (`publicOnly`).
    static let publicOnlyDeadline: TimeInterval = 30

    private init() {}

    func state(_ url: String) -> State? { states[PodcastSubscription.feedKey(url)] }

    func feed(_ url: String) -> PodcastFeed? {
        if case .loaded(let feed) = state(url) { return feed }
        return nil
    }

    /// Every feed held that a GUID may be looked up in, by the URL it opens
    /// with: all but `claimedGUIDOnly` ones, unless you subscribe to them.
    var guidLookupFeeds: [String: PodcastFeed] {
        var out: [String: PodcastFeed] = [:]
        for (key, state) in states {
            guard case .loaded(let feed) = state else { continue }
            if claimedGUIDOnly.contains(key),
               !PodcastSubscriptionStore.shared.contains(.feed(feed.feedURL ?? key)) { continue }
            out[feed.feedURL ?? key] = feed
        }
        return out
    }


    /// Fetches `url` unless a fresh copy is held (`force` always).
    /// `publicOnly` asks only a public address, and drops the reply unless
    /// every peer it came from was public, for a feed someone else picked: a boost note
    /// (`BoostNoteResolver`) or a follow (`PodcastFollowsSection`). It sticks
    /// to the feed (`strangerPicked`) until you subscribe.
    func load(_ url: String, force: Bool = false, publicOnly: Bool = false) async {
        let key = PodcastSubscription.feedKey(url)
        let publicOnly = isPublicOnly(url, asked: publicOnly)
        if let task = inFlight[key] { await task.value; return }
        if !force, case .loaded = states[key], let at = loadedAt[key],
           Date().timeIntervalSince(at) < Self.keepFor { return }
        if states[key] == nil || force { states[key] = .loading }
        let task = Task { [weak self] in
            let result = await Self.fetch(url, publicOnly: publicOnly)
            guard let self else { return }
            switch result {
            case .success(let feed):
                self.states[key] = .loaded(feed)
                self.loadedAt[key] = Date()
                if publicOnly, !feed.guidIsBound(toURL: url) { self.claimedGUIDOnly.insert(key) }
            case .failure(let error):
                // Keep a copy we already had over a failed refresh.
                if case .loaded = self.states[key] {} else { self.states[key] = .failed(error.message) }
            }
            self.inFlight[key] = nil
        }
        inFlight[key] = task
        await task.value
    }

    /// Whether a load of `url` must be `publicOnly`: asked for, or first
    /// loaded that way and not subscribed to. Records a `publicOnly` ask,
    /// unless you already subscribe.
    func isPublicOnly(_ url: String, asked: Bool) -> Bool {
        let key = PodcastSubscription.feedKey(url)
        if PodcastSubscriptionStore.shared.contains(.feed(url)) { return false }
        if asked {
            strangerPicked.insert(key)
            return true
        }
        return strangerPicked.contains(key)
    }

    struct LoadError: Error {
        let message: String
    }

    /// `publicOnly` asks `nameCheck` before the first request; redirects and
    /// the connected peers are checked by `PeerCheckingDelegate`.
    nonisolated static func fetch(_ url: String, publicOnly: Bool = false,
                                  nameCheck: (URL) -> Bool = PeerCheckedImageFetch.nameAllowed) async -> Result<PodcastFeed, LoadError> {
        guard let u = URL(string: url) else { return .failure(LoadError(message: "That isn't a web link.")) }
        if publicOnly, !nameCheck(u) { return .failure(LoadError(message: "Couldn't reach the show's server.")) }
        var request = URLRequest(url: u, timeoutInterval: timeout)
        request.setValue("application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5",
                         forHTTPHeaderField: "Accept")
        // A reply from URLSession's cache has no peer in its metrics, so the
        // peer check needs a fresh fetch.
        if publicOnly { request.cachePolicy = .reloadIgnoringLocalCacheData }
        do {
            let data: Data
            let response: URLResponse
            if publicOnly {
                // Someone else's feed: stream it with a hard cap and a total
                // deadline, so an endless body can't grow memory (Tron, #3960).
                let peerCheck = PeerCheckingDelegate()
                let (bytes, reply) = try await URLSession.shared.bytes(for: request, delegate: peerCheck)
                defer { bytes.task.cancel() }
                let body = try await LinkPreviewService.readPrefix(of: bytes, limit: PodcastFeedParser.maxFeedBytes + 1,
                                                                   deadline: Self.publicOnlyDeadline)
                guard body.count <= PodcastFeedParser.maxFeedBytes else {
                    return .failure(LoadError(message: "This feed is too big to read."))
                }
                await peerCheck.waitForPeers(timeout: LinkPreviewService.metricsWait)
                guard peerCheck.peersWerePublic else { return .failure(LoadError(message: "Couldn't reach the show's server.")) }
                (data, response) = (body, reply)
            } else {
                (data, response) = try await URLSession.shared.data(for: request)
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(LoadError(message: "The show's server answered \(http.statusCode)."))
            }
            guard data.count <= PodcastFeedParser.maxFeedBytes else {
                return .failure(LoadError(message: "This feed is too big to read."))
            }
            guard let feed = PodcastFeedParser.parse(data, feedURL: url) else {
                return .failure(LoadError(message: "That link isn't a podcast feed."))
            }
            return .success(feed)
        } catch {
            return .failure(LoadError(message: "Couldn't reach the show's server."))
        }
    }
}
