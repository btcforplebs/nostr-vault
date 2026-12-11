import Foundation

/// Following-likes through the engine (lanes A-L, A-X2; twin of Android's
/// `relayloading/EngineFollowing.kt`). The engine pulls the follows' notes
/// from their own relays (NIP-65 outbox, coverage 2, cap 20), so the app no
/// longer dials those relays itself: the feed's sockets are the Vault routes
/// and your own read relays (`refreshOutboxPlan` plans no outbox relays),
/// and "more" is asked of the engine:
///
///  - on open and refresh, the newest page (`refreshFollowingFromEngine`);
///  - while the feed's sockets are open, the newest page again every
///    `engineFollowingRefresh` (`keepFollowingFresh`): a follow who posts
///    only to their own relays has no live REQ from the app any more;
///  - on scroll, the page older than the bottom (`loadOlderFollowingFromEngine`),
///    before the /feed page reads that window.
///
/// The owner's plain Following is the engine's own "following" feed
/// (`LoadOlderC`), which its feed sync keeps in /feed. Every other
/// Following-like (a second account, Articles / Polls / Media on Following)
/// asks `LoadPostsC` for its follow set and kinds: what the engine keeps in
/// /feed arrives through the live /feed REQ, and the rest (notes of people
/// only that account follows) comes back in the answer and is fed to the
/// feed here (`showEngineEvents`), as an outbox socket's notes were.
///
/// When the engine isn't running (`EngineFallback`), the app's own outbox
/// plan runs, as before.
extension FeedService {
    /// How long a scroll's /feed page waits for the engine's older page.
    static let engineOlderWait: TimeInterval = 8
    /// How often an open Following asks the engine for the newest page.
    static let engineFollowingRefresh: TimeInterval = 120

    /// Whether the engine fetches this feed's follows from their own relays:
    /// any Following-like, any account, while the engine runs.
    var engineOwnsFollowing: Bool {
        isFollowingLikeFeed && localFeedURL != nil && !EngineFallback.active
            && !NostrService.shared.activeHexPubkey.isEmpty
    }

    /// Following, Articles / Polls on Following, or Media on Following.
    var isFollowingLikeFeed: Bool {
        isFollowSetMode || (feedMode == .media && mediaFeedMode == .following)
    }

    /// The owner's plain Following: the engine's own "following" feed.
    private var isEngineFollowingFeed: Bool {
        let nostr = NostrService.shared
        return feedMode == .following
            && nostr.activeHexPubkey.lowercased() == nostr.ownerHexPubkey.lowercased()
    }

    /// One engine page older than `until` of this feed. Read on main, then
    /// the call runs off main.
    ///
    /// Older pages keep their own scroll: the newest page (open, refresh,
    /// every `engineFollowingRefresh`) asks from now, which resets the book
    /// it uses, and would send the next older page back up to the top
    /// (Tron #3555 S1). The owner's plain Following is the engine's fixed
    /// "following" book (LoadOlderC), as since A-L.
    private func enginePage(until: Int64, older: Bool = false) -> () async -> LoadResult? {
        if isEngineFollowingFeed {
            return { await EngineLoads.loadOlder(feed: "following", until: until) }
        }
        let authors = followSetFeedAuthors, kinds = primaryFeedKinds
        let scroll = older ? engineOlderScroll : nil
        return { await EngineLoads.loadPosts(authors: authors, kinds: kinds, until: until, scroll: scroll) }
    }

    /// The older pages' scroll name: one per account, feed and feed load.
    /// The generation starts a new book on reload: the engine only resets a
    /// book when a page starts newer than its anchor, and a sparse feed
    /// reopened with nothing new would carry on from the old deep cursors
    /// (Tron #3555 low).
    var engineOlderScroll: String {
        "older:\(NostrService.shared.activeHexPubkey.lowercased()):\(feedMode.rawValue):\(mediaFeedMode):\(feedSubGeneration)"
    }

    /// The notes an engine page brought that it didn't keep in /feed, into
    /// the feed as a relay's would be (and into your relay, as an outbox
    /// socket's were). Only for the feed generation that asked: a tab or
    /// account switch since then makes them the old feed's.
    func showEngineEvents(_ events: [[String: Any]], generation: Int) {
        guard !events.isEmpty, generation == feedSubGeneration else { return }
        let subId = FeedSpeedPolicy.feedSubId(generation: generation, relaySuffix: "engine")
        let frames = events.compactMap { ev -> String? in
            guard let data = try? JSONSerialization.data(withJSONObject: ["EVENT", subId, ev] as [Any]) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        processingQueue.async { [weak self] in
            for frame in frames { self?.handleFeedRelayMessage(frame, totalRelays: 0, inject: true) }
        }
    }

    /// Asks the engine for the follows' newest notes; they land in /feed and
    /// on screen. One ask at a time: open, refresh and resume come together.
    func refreshFollowingFromEngine() {
        guard engineOwnsFollowing, !followedPubkeys.isEmpty, !EngineFollowingState.refreshing else { return }
        EngineFollowingState.refreshing = true
        let started = Date()
        let page = enginePage(until: Int64(Date().timeIntervalSince1970))
        let generation = feedSubGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            let res = await page()
            await MainActor.run { EngineFollowingState.refreshing = false }
            await self?.showEngineEvents(res?.events ?? [], generation: generation)
            LoadTiming.note("following newest page: stored=\(res?.stored ?? -1) relays=\(res?.relays ?? 0) unreached=\(res?.unreached.count ?? 0) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
    }

    /// The newest page again every `engineFollowingRefresh` while the engine
    /// owns Following and the feed's sockets are open. Restarted on each
    /// subscribe.
    func keepFollowingFresh() {
        EngineFollowingState.freshLoop?.cancel()
        guard engineOwnsFollowing else { return }
        EngineFollowingState.freshLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.engineFollowingRefresh * 1_000_000_000))
                guard let self, !Task.isCancelled, self.engineOwnsFollowing,
                      !self.isPaused, !self.feedClients.isEmpty else { return }
                self.refreshFollowingFromEngine()
            }
        }
    }

    /// The engine's page older than `until`, waited for up to
    /// `engineOlderWait`, so the /feed page that follows finds it there.
    func loadOlderFollowingFromEngine(until: Int64) async {
        let started = Date()
        let page = enginePage(until: until, older: true)
        let generation = feedSubGeneration
        // The engine call can't be cancelled: a task group would wait for it
        // past the timeout, so the first of the two resumes and the other
        // finds the continuation already used.
        let res: LoadResult? = await withCheckedContinuation { cont in
            let once = EngineOnce(cont)
            Task.detached(priority: .userInitiated) { [weak self] in
                let res = await page()
                // A late answer still shows what it brought.
                await self?.showEngineEvents(res?.events ?? [], generation: generation)
                once.resume(res)
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(Self.engineOlderWait * 1_000_000_000))
                once.resume(nil)
            }
        }
        LoadTiming.note("following older page from \(until): stored=\(res?.stored ?? -1) done=\(res?.done ?? false) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    }
}

/// Resumes its continuation once; later calls do nothing.
final class EngineOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    init(_ cont: CheckedContinuation<T, Never>) { self.cont = cont }
    func resume(_ value: T) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

@MainActor
private enum EngineFollowingState {
    static var refreshing = false
    static var freshLoop: Task<Void, Never>?
}
