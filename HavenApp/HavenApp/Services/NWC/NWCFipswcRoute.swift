import Foundation

/// The socket a FIPSWC link is spoken on: a loopback `ws://127.0.0.1:<port>/<token>`
/// whose every connection `FipsNodeStreamProxy` splices to a fresh FIPS Node
/// `stream` to Zeus's door (spec §2.0; this phone's own node npub hairpins).
/// One proxy per wallet key, kept while the app runs, so a re-send after
/// waking Zeus dials the same URL and gets a new stream.
///
/// Never a relay, never the account key: the reach is injected (the app
/// wires it to the UDP bridge, tests to a stub), and a failure throws the
/// §2.7 state. Blocking for about a second: call it off the main thread.
final class FipswcRoute: @unchecked Sendable {
    typealias Reach = (FipswcLink) -> (FipswcState, FipsNodeBridge.StreamGrant?)

    private let reach: Reach
    private let lock = NSLock()
    private var proxies: [String: (proxy: FipsNodeStreamProxy, url: URL)] = [:]

    init(reach: @escaping Reach) { self.reach = reach }

    /// The loopback WebSocket URL for `link`, after one reach proves the door
    /// is there now. The first connection uses that grant (good for 8 s);
    /// every later connection asks for a new stream. `onState` hears each reach.
    func socketURL(for link: FipswcLink, onState: @escaping (FipswcState) -> Void = { _ in }) throws -> URL {
        let (state, first) = reach(link)
        onState(state)
        guard state == .ready, let first else { throw FipswcFailure(state: state) }

        lock.lock()
        if let live = proxies[link.walletPubkey] {
            lock.unlock()
            // The fresh grant goes unused and times out on the node (10 s).
            return live.url
        }
        lock.unlock()

        let box = GrantBox(first)
        let reach = self.reach
        let proxy = FipsNodeStreamProxy {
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
        if let raced = proxies[link.walletPubkey] {
            lock.unlock()
            proxy.stop()
            return raced.url
        }
        proxies[link.walletPubkey] = (proxy, url)
        lock.unlock()
        return url
    }

    /// The wallet was disconnected or replaced: close its proxy.
    func release(wallet: String) {
        lock.lock()
        let p = proxies.removeValue(forKey: wallet.lowercased())
        lock.unlock()
        p?.proxy.stop()
    }

    /// Every proxy but `keep`'s (the saved link changed).
    func releaseAll(except keep: String? = nil) {
        lock.lock()
        let gone = proxies.filter { $0.key != keep?.lowercased() }
        for k in gone.keys { proxies.removeValue(forKey: k) }
        lock.unlock()
        gone.values.forEach { $0.proxy.stop() }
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
