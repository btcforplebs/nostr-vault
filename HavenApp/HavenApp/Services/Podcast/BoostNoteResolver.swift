import Foundation

/// Finds the episode a boost note (`BoostNote`) is about, on the device:
/// a feed already loaded with the note's show GUID, else the feed the
/// note's web page names in `<link rel="alternate">`. That feed must carry
/// the note's show GUID (`BoostNote.isShow`). No directory, no proxy
/// (Logen 2026-11-20). One lookup per boost; answers are kept in memory.
///
/// The page and the feed it names are both picked by whoever wrote the
/// note, so both go through the link-preview rule: https, a public name
/// (`PrivateHostGuard`) and a public peer on every hop. With Settings ›
/// Privacy › Load Link Previews off, nothing is asked of the page until the
/// listener taps Play (`network: true`).
@MainActor
final class BoostNoteResolver: ObservableObject {
    static let shared = BoostNoteResolver()

    enum State: Equatable {
        case resolving
        case found(PodcastEpisodeRef)
        case notFound
    }

    @Published private(set) var states: [BoostNote: State] = [:]
    private var inFlight: [BoostNote: Task<Void, Never>] = [:]

    private init() {}

    func state(_ boost: BoostNote) -> State? { states[boost] }

    /// Looks the boost up unless it has been already. Without `network`,
    /// only feeds already held are searched, and a miss is not remembered.
    func resolve(_ boost: BoostNote, network: Bool) async {
        if let task = inFlight[boost] { await task.value; return }
        if let s = states[boost], s != .resolving { return }
        if !network {
            if let ref = Self.held(boost) { states[boost] = .found(ref) }
            return
        }
        states[boost] = .resolving
        let task = Task { [weak self] in
            let found = await Self.find(boost)
            guard let self else { return }
            self.states[boost] = found.map(State.found) ?? .notFound
            self.inFlight[boost] = nil
        }
        inFlight[boost] = task
        await task.value
    }

    /// A show already loaded (subscribed, opened, boosted by follows).
    private static func held(_ boost: BoostNote) -> PodcastEpisodeRef? {
        guard boost.showGUID != nil else { return nil }
        for (url, feed) in PodcastFeedLoader.shared.loadedFeeds where boost.isShow(feed) {
            if let ref = episode(of: boost, in: feed, feedURL: url) { return ref }
        }
        return nil
    }

    private static func find(_ boost: BoostNote) async -> PodcastEpisodeRef? {
        if let ref = held(boost) { return ref }
        let loader = PodcastFeedLoader.shared
        guard let page = boost.pageURL, let feedURL = await feedURL(onPage: page),
              await publicName(feedURL) else { return nil }
        await loader.load(feedURL.absoluteString, publicOnly: true)
        guard let feed = loader.feed(feedURL.absoluteString), boost.isShow(feed) else { return nil }
        return episode(of: boost, in: feed, feedURL: feedURL.absoluteString)
    }

    private static func episode(of boost: BoostNote, in feed: PodcastFeed, feedURL: String) -> PodcastEpisodeRef? {
        guard let item = feed.playableEpisodes.first(where: boost.matches) else { return nil }
        return PodcastEpisodeRef(episode: item, feed: feed, feedURL: feedURL)
    }

    /// The feed a web page names, read the way a link preview reads a page
    /// (`LinkPreviewService`): HTML only, the `<head>` part parsed, and
    /// nothing used unless every peer it connected to was public.
    nonisolated static func feedURL(onPage page: URL) async -> URL? {
        guard await publicName(page) else { return nil }
        var request = URLRequest(url: page)
        request.timeoutInterval = 10
        request.httpShouldHandleCookies = false
        // A cached reply has no peer in its metrics; the check needs the wire.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(LinkPreviewService.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        do {
            let peerCheck = PeerCheckingDelegate()
            let (bytes, response) = try await MediaSessionService.shared.session.bytes(for: request, delegate: peerCheck)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/html") == true
            else { return nil }
            // Read to the end (up to `maxReadBytes`) rather than cancel at
            // the prefix: a cancelled HTTP/3 task reports no transactions in
            // its metrics, so the peer check below could never pass for a
            // QUIC site such as onlyboosts.social once Alt-Svc is cached.
            let all = try await LinkPreviewService.readPrefix(of: bytes, limit: BoostPageFeedLink.maxReadBytes,
                                                              deadline: LinkPreviewService.pageDeadline)
            if all.count >= BoostPageFeedLink.maxReadBytes { bytes.task.cancel() }
            await peerCheck.waitForPeers(timeout: LinkPreviewService.metricsWait)
            let data = all.prefix(BoostPageFeedLink.maxPageBytes)
            guard peerCheck.peersWerePublic,
                  let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            else { return nil }
            return BoostPageFeedLink.feedURL(inHTML: html, page: page)
        } catch {
            return nil
        }
    }

    /// https, a public name, resolving only to public addresses. Off the
    /// main actor: the name is looked up.
    nonisolated static func publicName(_ url: URL) async -> Bool {
        url.scheme?.lowercased() == "https" && PeerCheckedImageFetch.nameAllowed(url)
    }
}
