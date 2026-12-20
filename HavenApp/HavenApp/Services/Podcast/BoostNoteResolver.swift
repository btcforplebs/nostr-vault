import Foundation

/// Finds the episode a boost note (`BoostNote`) is about, on the device,
/// in two steps so scrolling stays light (Tron, #3960):
/// 1. `prepare` (on screen): a feed already held whose GUID can be trusted
///    (`PodcastFeedLoader.guidLookupFeeds`), else the note's web page, read
///    for the feed it names (`<link rel="alternate">`) and its `og:image`.
///    No feed is downloaded yet, and Podcast Index is never asked while
///    scrolling (Tron, #3974).
/// 2. `play` (on tap): the feed is loaded and the item found. When the
///    page names no feed (Boost Me Bitch, Fountain) or there is no page,
///    the feed Podcast Index files under the note's show GUID
///    (`PodcastIndexClient`, when the build has a key) is used instead
///    (Logen 2026-12-19).
/// The feed must carry the note's show GUID (`BoostNote.isShow`). That ties
/// it to the note's own claim, not to the real show, so a feed whose URL
/// doesn't hash to its GUID never answers anyone else's GUID lookup
/// (`PodcastFeedLoader.claimedGUIDOnly`), and the row names its host.
/// Answers are kept in memory.
///
/// The page and the feed it names are both picked by whoever wrote the
/// note, so both go through the link-preview rule: https, a public name
/// (`PrivateHostGuard`) and a public peer on every hop. With Settings ›
/// Privacy › Load Link Previews off, nothing is asked of the page until the
/// listener taps Play.
@MainActor
final class BoostNoteResolver: ObservableObject {
    static let shared = BoostNoteResolver()

    /// What the note's page names, before the feed is read.
    struct PageLink: Hashable {
        let feedURL: URL
        let artworkURL: URL?
    }

    enum State: Equatable {
        /// Reading the page, or (after a tap) the feed.
        case resolving
        /// The page names a feed; Play reads it.
        case page(PageLink)
        /// No feed from the page; Play asks Podcast Index by the show GUID.
        case indexOnTap
        case found(PodcastEpisodeRef)
        case notFound
    }

    @Published private(set) var states: [BoostNote: State] = [:]
    private var inFlight: [BoostNote: Task<Void, Never>] = [:]

    private init() {}

    func state(_ boost: BoostNote) -> State? { states[boost] }

    /// Step 1, for a row on screen. Without `network`, only feeds already
    /// held are searched, and a miss is not remembered.
    func prepare(_ boost: BoostNote, network: Bool) async {
        if let task = inFlight[boost] { await task.value; return }
        if states[boost] != nil { return }
        if let ref = Self.held(boost) { states[boost] = .found(ref); return }
        guard network else { return }
        await run(boost) {
            if let page = boost.pageURL, let link = await Self.pageLink(on: page),
               await Self.publicName(link.feedURL) { return .page(link) }
            return Self.canAskIndex(boost) ? .indexOnTap : .notFound
        }
    }

    /// Step 2, on tap: the episode, reading the page first if step 1 hasn't.
    func play(_ boost: BoostNote) async -> PodcastEpisodeRef? {
        if let task = inFlight[boost] { await task.value }
        if states[boost] == nil || states[boost] == .resolving { await prepare(boost, network: true) }
        switch states[boost] {
        case .found(let ref): return ref
        case .page(let link):
            await run(boost) { await Self.read(link, for: boost) }
            if case .found(let ref) = states[boost] { return ref }
            return nil
        case .indexOnTap:
            await run(boost) {
                guard let link = await Self.indexLink(boost) else {
                    // A failed call (not a reply) leaves Play able to ask again.
                    let answered = await PodcastIndexClient.shared.answered(guid: boost.showGUID ?? "")
                    return answered ? .notFound : .indexOnTap
                }
                return await Self.read(link, for: boost)
            }
            if case .found(let ref) = states[boost] { return ref }
            return nil
        default:
            return nil
        }
    }

    private func run(_ boost: BoostNote, _ work: @escaping @MainActor () async -> State) async {
        states[boost] = .resolving
        let task = Task { [weak self] in
            let next = await work()
            guard let self else { return }
            self.states[boost] = next
            self.inFlight[boost] = nil
        }
        inFlight[boost] = task
        await task.value
    }

    /// Loads the feed `link` names (publicOnly) and finds the item.
    private static func read(_ link: PageLink, for boost: BoostNote) async -> State {
        let url = link.feedURL.absoluteString
        let loader = PodcastFeedLoader.shared
        await loader.load(url, publicOnly: true)
        guard let feed = loader.feed(url), boost.isShow(feed),
              let ref = episode(of: boost, in: feed, feedURL: url) else { return .notFound }
        return .found(ref)
    }

    /// Whether Play may ask Podcast Index: the note has a show GUID and the
    /// build has a key.
    private static func canAskIndex(_ boost: BoostNote) -> Bool {
        boost.showGUID != nil && PodcastIndexClient.isConfigured
    }

    /// A show already loaded (subscribed, opened, boosted by follows) whose
    /// GUID can be trusted.
    private static func held(_ boost: BoostNote) -> PodcastEpisodeRef? {
        guard boost.showGUID != nil else { return nil }
        for (url, feed) in PodcastFeedLoader.shared.guidLookupFeeds.sorted(by: { $0.key < $1.key })
        where boost.isShow(feed) {
            if let ref = episode(of: boost, in: feed, feedURL: url) { return ref }
        }
        return nil
    }

    private static func episode(of boost: BoostNote, in feed: PodcastFeed, feedURL: String) -> PodcastEpisodeRef? {
        guard !feed.isBlocked, let item = boost.item(in: feed.playableEpisodes) else { return nil }
        return PodcastEpisodeRef(episode: item, feed: feed, feedURL: feedURL)
    }

    /// Whether the feed's GUID is only its own claim (see the type's note).
    static func claimsGUIDOnly(_ ref: PodcastEpisodeRef) -> Bool {
        guard case .feed(let url) = ref.show else { return false }
        return PodcastFeedLoader.shared.claimedGUIDOnly.contains(PodcastSubscription.feedKey(url))
    }

    /// The feed Podcast Index files under the note's show GUID, and its
    /// artwork. Only on tap. The feed URL is the index's, not the note's,
    /// but the feed is still read `publicOnly` and must carry the GUID.
    nonisolated static func indexLink(_ boost: BoostNote) async -> PageLink? {
        guard let guid = boost.showGUID, PodcastIndexClient.isConfigured,
              let show = await PodcastIndexClient.shared.show(guid: guid),
              await publicName(show.feedURL) else { return nil }
        return PageLink(feedURL: show.feedURL, artworkURL: show.artworkURL)
    }

    /// The feed a web page names and its og:image, read the way a link
    /// preview reads a page (`LinkPreviewService`): HTML only, the `<head>`
    /// part parsed, and nothing used unless every peer it connected to was
    /// public.
    nonisolated static func pageLink(on page: URL) async -> PageLink? {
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
            guard let feed = BoostPageFeedLink.feedURL(inHTML: html, page: page) else { return nil }
            return PageLink(feedURL: feed, artworkURL: BoostPageFeedLink.imageURL(inHTML: html, page: page))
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
