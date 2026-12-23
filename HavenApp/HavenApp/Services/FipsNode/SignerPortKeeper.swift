import Foundation

/// The loopback port kept for each FIPS signer (`FipsNodeStreamProxy`), and
/// the ws URL Go was given for it.
///
/// Go dials that URL for every request, for as long as its session lives. iOS
/// can close the port while the app is suspended, so it is tested, and opened
/// again if dead, on every return to the front (`reviveAll`) and before the
/// URL is given out again (`url`).
final class SignerPortKeeper: @unchecked Sendable {
    private struct Held {
        let proxy: FipsNodeStreamProxy
        let ws: String
        /// False until `url` gave this URL out: Go must log in with it first.
        var given: Bool
    }

    /// One check or opening at a time, so two quick returns can't both reopen
    /// a port. Held for seconds: never taken on the main thread.
    private let turn = NSLock()
    /// Guards `held`, only for a moment.
    private let lock = NSLock()
    private var held: [String: Held] = [:]
    /// The signer's port number changed: close its Go session, which would
    /// dial the old one for ever. Called before the new URL is given out.
    private let onMoved: (String) -> Void
    private let log: (String) -> Void

    init(onMoved: @escaping (String) -> Void, log: @escaping (String) -> Void) {
        self.onMoved = onMoved
        self.log = log
    }

    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return held.isEmpty }

    /// The URL for this signer, on a port that works; `make` builds the proxy
    /// the first time. `changed`: a live session must not be reused. Nil when
    /// no port could be opened. Blocks: call it off the main thread.
    func url(for signer: String, make: () -> FipsNodeStreamProxy) -> (ws: String, changed: Bool)? {
        turn.lock()
        defer { turn.unlock() }
        if let old = peek(signer) {
            _ = revive(signer, old)
        } else {
            let proxy = make()
            guard let ws = proxy.start() else { return nil }
            lock.lock()
            held[signer] = Held(proxy: proxy, ws: ws, given: false)
            lock.unlock()
        }
        lock.lock()
        defer { lock.unlock() }
        guard let now = held[signer], now.proxy.isOpen else { return nil }
        held[signer]?.given = true
        return (now.ws, !now.given)
    }

    /// Back at the front: tests every port and reopens the dead ones. The
    /// signers whose port number changed, which must log in again. Blocks for
    /// up to a few seconds: call it off the main thread.
    func reviveAll() -> [String] {
        turn.lock()
        defer { turn.unlock() }
        lock.lock()
        let all = held
        lock.unlock()
        return all.filter { revive($0.key, $0.value) }.map(\.key)
    }

    /// The signer's session is gone: close its port.
    func release(_ signer: String) {
        lock.lock()
        let old = held.removeValue(forKey: signer)
        lock.unlock()
        old?.proxy.stop()
    }

    func peekForTests(_ signer: String) -> FipsNodeStreamProxy? { peek(signer)?.proxy }

    private func peek(_ signer: String) -> Held? { lock.lock(); defer { lock.unlock() }; return held[signer] }

    /// True when the signer is on a new port number. `turn` is held.
    private func revive(_ signer: String, _ old: Held) -> Bool {
        // No port, token or signer in these lines.
        switch old.proxy.revive() {
        case .healthy: log("NIP-46: signer port OK"); return false
        case .reopened: log("NIP-46: signer port dead, reopened"); return false
        case .lost: break
        }
        // Released meanwhile: nothing to keep.
        guard peek(signer)?.proxy === old.proxy else { return false }
        let new = old.proxy.replacement()
        guard let ws = new.start() else { log("NIP-46: signer port dead, could not open one"); return false }
        onMoved(signer)
        lock.lock()
        let still = held[signer]?.proxy === old.proxy
        if still { held[signer] = Held(proxy: new, ws: ws, given: false) }
        lock.unlock()
        guard still else { new.stop(); return false }
        old.proxy.stop()
        log("NIP-46: signer port dead and taken, moved to a new one; logging in again")
        return true
    }
}
