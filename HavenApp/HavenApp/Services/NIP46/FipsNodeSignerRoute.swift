import Foundation

/// A FIPS signer reached through the FIPS Node app (spec §1.3-1.4), the
/// route `FipsSignerLink` takes first: bridge v2 with the pinned node, then
/// `stream` to the signer's node (the pinned node itself hairpins to the door
/// on this phone). A loopback proxy (`FipsNodeStreamProxy`) carries the
/// stream, and Go logs in with its ws URL as the link's only "relay". When
/// FIPS Node doesn't answer at all, `goLink` returns nil and `FipsSignerLink`
/// uses this app's own engine (still mesh only). Once FIPS Node answers, any
/// failure throws with the pill's text (§1.5); never a relay.
enum FipsNodeSignerRoute {
    private static let lock = NSLock()
    /// The proxy per signer session key, and the ws URL Go was given.
    nonisolated(unsafe) private static var proxies: [String: (proxy: FipsNodeStreamProxy, ws: String)] = [:]

    enum Failure: Error, LocalizedError, Equatable {
        case brokenLink
        case state(FipsSignerState)
        var errorDescription: String? {
            switch self {
            case .brokenLink: return "This FIPS signer link is broken. Copy a new one from the signer app."
            case .state(let s): return s.text()
            }
        }
    }

    /// The link Go logs in with through FIPS Node, or nil when FIPS Node
    /// isn't there or isn't running (no answer on :4240). Blocks for a few
    /// seconds at most: call it off the main thread.
    nonisolated static func goLink(for link: String, info: BunkerURI.Info, installed: Bool = true) throws
        -> (link: String, pathChanged: Bool)? {
        let (state, first) = FipsNodePairing.reach(signerNode: info.fipsNode, port: info.fipsPort, installed: installed)
        if state == .tunnelOff || state == .notInstalled { return nil }
        Task { @MainActor in FipsNodePairing.shared.show(state) }
        guard state == .ready, let first else { throw Failure.state(state) }

        lock.lock()
        if let live = proxies[info.signerPubkey] {
            lock.unlock()
            // Same proxy, same URL: a live session keeps working; the unused
            // grant just times out on the node (10 s).
            guard let out = BunkerURI.withMeshRelay(link, meshRelay: live.ws) else { throw Failure.brokenLink }
            return (out, false)
        }
        lock.unlock()

        // The first connection uses the grant we already have (good for 10 s
        // on the node); every later one asks for a new stream.
        let firstBox = GrantBox(first)
        let proxy = FipsNodeStreamProxy {
            if let g = firstBox.take() { return g }
            let (s, g) = FipsNodePairing.reach(signerNode: info.fipsNode, port: info.fipsPort, installed: true)
            Task { @MainActor in FipsNodePairing.shared.show(s) }
            return g
        }
        guard let ws = proxy.start(), let out = BunkerURI.withMeshRelay(link, meshRelay: ws) else {
            proxy.stop()
            throw Failure.state(.unreachable(lastReached: FipsNodePairing.lastReached))
        }
        lock.lock()
        proxies[info.signerPubkey] = (proxy, ws)
        lock.unlock()
        // A new path: a live session still points at an old port and must log in again.
        return (out, true)
    }

    /// The signer's session is gone (sign-out, or a dropped session): close its proxy.
    nonisolated static func release(signer: String) {
        lock.lock()
        let p = proxies.removeValue(forKey: signer)
        lock.unlock()
        p?.proxy.stop()
    }

    /// The grant from the check, used once within 8 s.
    private final class GrantBox: @unchecked Sendable {
        private let lock = NSLock()
        private var grant: FipsBridgeV2Client.StreamGrant?
        private let made = Date()
        init(_ g: FipsBridgeV2Client.StreamGrant) { grant = g }
        func take() -> FipsBridgeV2Client.StreamGrant? {
            lock.lock(); defer { lock.unlock() }
            defer { grant = nil }
            return Date().timeIntervalSince(made) < 8 ? grant : nil
        }
    }
}
