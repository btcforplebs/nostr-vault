import Foundation

/// One relay of a profile's load, riding the app's shared lookup socket for
/// that relay (`LookupSocketPool`) instead of a socket of its own.
///
/// Every profile open used to dial a new socket per relay, each with its own
/// TLS handshake: 100-1,400 ms before the first post, warm reopens included
/// (12-07 measure). The pool keeps one socket per relay open while lookups
/// use it (profile names, lists, the header lookup that starts with the
/// same open), so an open usually finds it already connected. A relay that
/// failed recently is cooling down in the pool and is skipped at once
/// instead of being dialled and waited out again.
///
/// Frames are parsed off the main thread, in arrival order, and handed back
/// on the main queue.
@MainActor
final class ProfileRelayLink {
    let url: URL
    private let pool: LookupSocketPool
    private let parseQueue: DispatchQueue
    private let onMessage: (ProfileRelayMessage) -> Void
    private let onUnanswered: (String) -> Void
    private var lookups: [String: LookupSocketPool.Lookup] = [:]

    /// The opening subscription stays open while the page is up: it is how
    /// new posts arrive. The pool needs a bound; the page closes it first.
    static let openSubscriptionTimeout: TimeInterval = 6 * 3600
    /// A page's own bound. The page's fallback timer is shorter.
    static let pageTimeout: TimeInterval = 10

    /// `onUnanswered(subId)`: the subscription ended with no EOSE or CLOSED
    /// from the relay (refused socket, cooling down, timed out).
    init(url: URL, pool: LookupSocketPool = .shared, parseQueue: DispatchQueue,
         onMessage: @escaping (ProfileRelayMessage) -> Void,
         onUnanswered: @escaping (String) -> Void) {
        self.url = url
        self.pool = pool
        self.parseQueue = parseQueue
        self.onMessage = onMessage
        self.onUnanswered = onUnanswered
    }

    /// Sends `["REQ", subId, ...filters]`. `keepOpen` leaves it open past
    /// EOSE (the opening load); otherwise it ends at EOSE (pages).
    func request(subId: String, filters: [[String: Any]], keepOpen: Bool) {
        let parseQueue = parseQueue
        let lookup = pool.query(
            url: url, subId: subId, filters: filters,
            timeout: keepOpen ? Self.openSubscriptionTimeout : Self.pageTimeout,
            endAtEose: !keepOpen,
            onMessage: { [weak self] frame in
                parseQueue.async {
                    guard let message = ProfileRelayMessage(frame) else { return }
                    DispatchQueue.main.async { self?.onMessage(message) }
                }
            },
            onEnd: { [weak self] outcome in
                guard let self else { return }
                self.lookups[subId] = nil
                guard ProfileRelayLink.isUnanswered(outcome) else { return }
                // After the frames already queued for parsing, so a relay's
                // EOSE is never overtaken by its own failure notice.
                parseQueue.async {
                    DispatchQueue.main.async { [weak self] in self?.onUnanswered(subId) }
                }
            })
        if let lookup { lookups[subId] = lookup }
    }

    /// Ends one subscription (CLOSE on the shared socket).
    func close(subId: String) {
        lookups.removeValue(forKey: subId)?.cancel()
    }

    /// Ends every subscription of this link. The shared socket stays for the
    /// next lookup and closes itself once idle.
    func disconnect() {
        let open = lookups.values
        lookups.removeAll()
        for lookup in open { lookup.cancel() }
    }

    /// An outcome where the relay sent no answer of its own.
    nonisolated static func isUnanswered(_ outcome: LookupSocketPool.Outcome) -> Bool {
        switch outcome {
        case .eose, .closed, .cancelled: return false
        case .timeout, .failed, .skipped: return true
        }
    }
}
