import Foundation

/// Following through the engine (lane A-L, twin of Android's
/// `relayloading/EngineFollowing.kt`). The engine's feed sync already pulls
/// the follows' notes from their own relays (NIP-65 outbox, coverage 2, cap
/// 20) into the Vault's /feed, so the app no longer dials those relays
/// itself: Following's sockets are the Vault routes and your own read
/// relays (`refreshOutboxPlan` plans no outbox relays), and "more" is asked
/// of the engine:
///
///  - on open and refresh, the newest page (`refreshFollowingFromEngine`);
///    what it stores reaches the screen through the live /feed REQ;
///  - while the feed's sockets are open, the newest page again every
///    `engineFollowingRefresh` (`keepFollowingFresh`): the engine's own sync
///    runs hourly at most, and a follow who posts only to their own relays
///    has no live REQ from the app any more;
///  - on scroll, the page older than the bottom (`loadOlderFollowingFromEngine`),
///    before the /feed page reads that window.
///
/// When the engine isn't running (import, a stop) Following keeps the app's
/// own outbox plan, as before.
extension FeedService {
    /// How long a scroll's /feed page waits for the engine's older page.
    static let engineOlderWait: TimeInterval = 8
    /// How often an open Following asks the engine for the newest page.
    static let engineFollowingRefresh: TimeInterval = 120

    /// Whether the engine fetches this feed's follows from their own relays.
    /// Only for the owner's Following: the engine's follow set (and its feed
    /// sync) is the owner's, so a second account keeps the app's own plan.
    var engineOwnsFollowing: Bool {
        let nostr = NostrService.shared
        return feedMode == .following && localFeedURL != nil && EngineLoads.running
            && !nostr.activeHexPubkey.isEmpty
            && nostr.activeHexPubkey.lowercased() == nostr.ownerHexPubkey.lowercased()
    }

    /// Asks the engine for the follows' newest notes; they land in /feed and
    /// on screen. One ask at a time: open, refresh and resume come together.
    func refreshFollowingFromEngine() {
        guard engineOwnsFollowing, !followedPubkeys.isEmpty, !EngineFollowingState.refreshing else { return }
        EngineFollowingState.refreshing = true
        let started = Date()
        Task.detached(priority: .userInitiated) {
            let res = await EngineLoads.loadOlder(feed: "following", until: Int64(Date().timeIntervalSince1970))
            await MainActor.run { EngineFollowingState.refreshing = false }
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
        // The engine call can't be cancelled: a task group would wait for it
        // past the timeout, so the first of the two resumes and the other
        // finds the continuation already used.
        let res: LoadResult? = await withCheckedContinuation { cont in
            let once = EngineOnce(cont)
            Task.detached(priority: .userInitiated) {
                once.resume(await EngineLoads.loadOlder(feed: "following", until: until))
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
