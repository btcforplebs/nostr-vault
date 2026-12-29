import Foundation

/// The socket a FIPSWC link is spoken on: a loopback `ws://127.0.0.1:<port>/<token>`
/// whose every connection `FipsNodeStreamProxy` splices to a fresh FIPS Node
/// `stream` to Zeus's door (spec §2.0; this phone's own node npub hairpins).
/// One proxy per link, kept while its port works, so a re-send after
/// waking Zeus dials the same URL and gets a new stream.
///
/// iOS can close the port while the app is suspended, so it is tested before
/// its URL is given out again, by the signer's rules
/// (`FipsNodeStreamProxy.test`): only a refused call means dead, a slow port
/// is kept, a silent one is given up. Unlike the signer's, a dead port is
/// never opened again on the same URL: a payment sent before the lock re-sends
/// to the URL it has, and must not go out a second time because of us. It
/// ends as "may still pay"; the next request gets a new URL.
///
/// Never a relay, never the account key: the reach is injected (the app
/// wires it to the UDP bridge, tests to a stub), and a failure throws the
/// §2.7 state. Blocks for about a second, and about 14 s more when the port
/// is silent: call it off the main thread.
final class FipswcRoute: @unchecked Sendable {
    typealias Reach = (FipswcLink) -> (FipswcState, FipsNodeBridge.StreamGrant?)

    private let reach: Reach
    private let patience: TimeInterval
    private let log: (String) -> Void
    /// One port test or opening at a time. Never taken on the main thread.
    private let turn = NSLock()
    /// Guards the four below, only for a moment.
    private let lock = NSLock()
    private var proxies: [FipswcLink: (proxy: FipsNodeStreamProxy, url: URL)] = [:]
    /// Given up, but a payment may still wait for its answer on an open
    /// connection: kept until those have closed.
    private var retired: [FipsNodeStreamProxy] = []
    /// The requests now in `socketURL`. `release` takes out its link's.
    private var asking: [UUID: FipswcLink] = [:]
    /// Connect tests running now, by link.
    private var testing: [FipswcLink: Int] = [:]

    init(patience: TimeInterval = 10, log: @escaping (String) -> Void = { _ in }, reach: @escaping Reach) {
        self.patience = patience
        self.log = log
        self.reach = reach
    }

    /// The loopback WebSocket URL for `link`, after one reach proves the door
    /// is there now. The first connection uses that grant (good for 8 s);
    /// every later connection asks for a new stream. `onState` hears each reach.
    func socketURL(for link: FipswcLink, onState: @escaping (FipswcState) -> Void = { _ in }) throws -> URL {
        let id = UUID()
        lock.withLock { asking[id] = link }
        defer { lock.withLock { asking[id] = nil } }
        let (state, first) = reach(link)
        onState(state)
        guard state == .ready, let first else { throw FipswcFailure(state: state) }
        let box = GrantBox(first)

        turn.lock()
        defer { turn.unlock() }
        // The fresh grant goes unused then, and times out on the node (10 s).
        let url = workingURL(link)
        // Disconnected meanwhile: nothing may be opened for it.
        guard isAsking(id) else { throw FipswcFailure(state: .unreachable(lastReached: nil)) }
        if let url { return url }

        let reach = self.reach
        let proxy = FipsNodeStreamProxy(patience: patience) {
            if let g = box.take() { return g }
            let (s, g) = reach(link)
            onState(s)
            return g
        }
        guard let text = proxy.start(), let url = URL(string: text) else {
            proxy.stop()
            throw FipswcFailure(state: .unreachable(lastReached: nil))
        }
        let still = lock.withLock {
            guard asking[id] != nil else { return false }
            proxies[link] = (proxy, url)
            return true
        }
        guard still else { proxy.stop(); throw FipswcFailure(state: .unreachable(lastReached: nil)) }
        return url
    }

    private func isAsking(_ id: UUID) -> Bool { lock.withLock { asking[id] != nil } }

    /// The link's URL if its port still works; nil when a new one is needed.
    /// `turn` is held.
    private func workingURL(_ link: FipswcLink) -> URL? {
        guard let held = peek(link) else { return nil }
        // No port, token or wallet in these lines.
        let why: String
        switch held.proxy.test() {
        case .silent: why = "silent for \(Int(patience)) s"
        case nil: why = "dead"
        default: return held.url
        }
        lock.lock()
        let still = proxies[link]?.proxy === held.proxy
        if still {
            proxies[link] = nil
            retire(held.proxy)
        }
        lock.unlock()
        // Disconnected during the test.
        guard still else { return nil }
        held.proxy.closeListener()
        log("NWC: wallet port \(why); opening a new one")
        return nil
    }

    private func peek(_ link: FipswcLink) -> (proxy: FipsNodeStreamProxy, url: URL)? {
        lock.lock(); defer { lock.unlock() }
        return proxies[link]
    }

    func peekForTests(_ link: FipswcLink) -> FipsNodeStreamProxy? { peek(link)?.proxy }

    /// This link was disconnected or replaced: closes its port, and a request
    /// still on its way to `socketURL`'s answer gets none. The same link
    /// connected again gets a new port. A connection already open is left to
    /// end by itself: a payment sent on it may still get its answer.
    /// Never blocks: called on the main thread.
    func release(_ link: FipswcLink) {
        lock.lock()
        asking = asking.filter { $0.value != link }
        let gone = proxies.removeValue(forKey: link)?.proxy
        if let gone { retire(gone) }
        lock.unlock()
        // Waits up to a second for the port to be free.
        if let gone { DispatchQueue.global(qos: .userInitiated).async { gone.closeListener() } }
    }

    /// The Wallet screen starts testing a pasted link.
    func testBegan(_ link: FipswcLink) { lock.withLock { testing[link, default: 0] += 1 } }

    /// That test is over. A link that wasn't kept (`saved` is another one or
    /// none) closes its port, unless it is being tested again already.
    func testEnded(_ link: FipswcLink, saved: FipswcLink?) {
        let last = lock.withLock {
            let left = (testing[link] ?? 1) - 1
            testing[link] = left > 0 ? left : nil
            return left <= 0
        }
        if last, saved != link { release(link) }
    }

    /// `lock` is held.
    private func retire(_ proxy: FipsNodeStreamProxy) {
        retired.removeAll { !$0.hasConnections }
        retired.append(proxy)
    }

    /// The grant from the check, used once within 8 s.
    private final class GrantBox: @unchecked Sendable {
        private let lock = NSLock()
        private var grant: FipsNodeBridge.StreamGrant?
        private let made = Date()
        init(_ g: FipsNodeBridge.StreamGrant) { grant = g }
        func take() -> FipsNodeBridge.StreamGrant? {
            lock.lock(); defer { lock.unlock() }
            defer { grant = nil }
            return Date().timeIntervalSince(made) < 8 ? grant : nil
        }
    }
}
