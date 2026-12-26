import Foundation

/// The socket a FIPSWC link is spoken on: a loopback `ws://127.0.0.1:<port>/<token>`
/// whose every connection `FipsNodeStreamProxy` splices to a fresh FIPS Node
/// `stream` to Zeus's door (spec §2.0; this phone's own node npub hairpins).
/// One proxy per wallet key, kept while its port works, so a re-send after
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
    /// Guards the two below, only for a moment.
    private let lock = NSLock()
    private var proxies: [String: (proxy: FipsNodeStreamProxy, url: URL)] = [:]
    /// Given up, but a payment may still wait for its answer on an open
    /// connection: kept until those have closed.
    private var retired: [(wallet: String, proxy: FipsNodeStreamProxy)] = []

    init(patience: TimeInterval = 10, log: @escaping (String) -> Void = { _ in }, reach: @escaping Reach) {
        self.patience = patience
        self.log = log
        self.reach = reach
    }

    /// The loopback WebSocket URL for `link`, after one reach proves the door
    /// is there now. The first connection uses that grant (good for 8 s);
    /// every later connection asks for a new stream. `onState` hears each reach.
    func socketURL(for link: FipswcLink, onState: @escaping (FipswcState) -> Void = { _ in }) throws -> URL {
        let (state, first) = reach(link)
        onState(state)
        guard state == .ready, let first else { throw FipswcFailure(state: state) }
        let box = GrantBox(first)

        turn.lock()
        defer { turn.unlock() }
        // The fresh grant goes unused then, and times out on the node (10 s).
        if let url = try workingURL(link.walletPubkey) { return url }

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
        lock.lock()
        proxies[link.walletPubkey] = (proxy, url)
        lock.unlock()
        return url
    }

    /// The wallet's URL if its port still works; nil when a new one is needed.
    /// `turn` is held.
    private func workingURL(_ wallet: String) throws -> URL? {
        guard let held = peek(wallet) else { return nil }
        // No port, token or wallet in these lines.
        let why: String
        switch held.proxy.test() {
        case .silent: why = "silent for \(Int(patience)) s"
        case nil: why = "dead"
        default: return held.url
        }
        lock.lock()
        let still = proxies[wallet]?.proxy === held.proxy
        if still {
            proxies[wallet] = nil
            retired.removeAll { !$0.proxy.hasConnections }
            retired.append((wallet, held.proxy))
        }
        lock.unlock()
        // Disconnected during the test: nothing may be opened for it.
        guard still else { throw FipswcFailure(state: .unreachable(lastReached: nil)) }
        held.proxy.closeListener()
        log("NWC: wallet port \(why); opening a new one")
        return nil
    }

    private func peek(_ wallet: String) -> (proxy: FipsNodeStreamProxy, url: URL)? {
        lock.lock(); defer { lock.unlock() }
        return proxies[wallet]
    }

    func peekForTests(_ wallet: String) -> FipsNodeStreamProxy? { peek(wallet)?.proxy }

    /// The wallet was disconnected or replaced: close its proxy.
    func release(wallet: String) {
        lock.lock()
        let p = proxies.removeValue(forKey: wallet.lowercased())
        let old = retired.filter { $0.wallet == wallet.lowercased() }
        retired.removeAll { $0.wallet == wallet.lowercased() }
        lock.unlock()
        p?.proxy.stop()
        old.forEach { $0.proxy.stop() }
    }

    /// Every proxy but `keep`'s (the saved link changed).
    func releaseAll(except keep: String? = nil) {
        lock.lock()
        let gone = proxies.filter { $0.key != keep?.lowercased() }
        for k in gone.keys { proxies.removeValue(forKey: k) }
        let old = retired.filter { $0.wallet != keep?.lowercased() }
        retired.removeAll { $0.wallet != keep?.lowercased() }
        lock.unlock()
        gone.values.forEach { $0.proxy.stop() }
        old.forEach { $0.proxy.stop() }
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
