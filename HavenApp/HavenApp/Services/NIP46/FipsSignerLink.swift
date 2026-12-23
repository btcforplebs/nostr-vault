import Foundation

/// Sign-in to a FIPS-only NIP-46 signer (Meshign): a bunker link with
/// `fips=<node npub>` and `fips_port` (or older `fips_addr`) and no relay.
///
/// On this branch the only way to the signer is the FIPS Node app (spec
/// §1.3-1.4): a plain v1 bridge `stream` to the signer's node (this phone's
/// own node npub hairpins to the door here). A
/// loopback proxy (`FipsNodeStreamProxy`) carries the stream, and Go logs in
/// with its ws URL as the link's only "relay". No relay is ever dialed for a
/// FIPS signer, under any failure (§1.5): a failure throws, with the pill's text.
enum FipsSignerLink {
    /// The proxy per signer session key, and the ws URL Go was given.
    private static let ports = SignerPortKeeper(
        onMoved: { signer in withCStrings([signer], { p in NIP46DropC(p[0]) }) },
        log: { line in
            // relay.log when stdout goes there (it comes back into Settings >
            // Logs from it), so a phone test can read it.
            if RelayProcessManager.stdoutToRelayLog {
                FileHandle.standardOutput.write(Data(ZapLogLine.line(line, level: "INFO").utf8))
            } else {
                Task { @MainActor in RelayProcessManager.shared.addLog(line, level: "INFO") }
            }
        })

    enum Failure: Error, LocalizedError, Equatable {
        case brokenLink
        case state(FipsSignerState)
        var errorDescription: String? {
            switch self {
            case .brokenLink: return "This FIPS signer link is broken. Copy a new one from Meshign."
            case .state(let s): return s.text()
            }
        }
    }

    /// The link Go logs in with: unchanged for a relay link; for a FIPS link,
    /// the same link with its relay set to the loopback proxy. Blocks for a
    /// few seconds at most: call it off the main thread.
    nonisolated static func goLink(for link: String, installed: Bool = true) throws -> (link: String, pathChanged: Bool) {
        guard let info = BunkerURI.parse(link), info.isFips else {
            // A FIPS link that does not parse is refused, never handed to Go
            // as it is: it may also carry a relay= (Tron's audit N6).
            if BunkerURI.namesFips(link) { throw Failure.brokenLink }
            return (link, false)
        }
        let (state, first) = FipsNodeBridgeClient.reach(signerNode: info.fipsNode, port: info.fipsPort, installed: installed)
        Task { @MainActor in FipsNodeBridgeClient.shared.show(state) }
        guard state == .ready, let first else { throw Failure.state(state) }

        // The first connection uses the grant we already have (good for 10 s
        // on the node); every later one asks for a new stream. With a port
        // already open the grant just times out on the node (10 s).
        let firstBox = GrantBox(first)
        let port = ports.url(for: info.signerPubkey) {
            FipsNodeStreamProxy {
                if let g = firstBox.take() { return g }
                let (s, g) = FipsNodeBridgeClient.reach(signerNode: info.fipsNode, port: info.fipsPort, installed: true)
                Task { @MainActor in FipsNodeBridgeClient.shared.show(s) }
                return g
            }
        }
        guard let port else { throw Failure.state(.unreachable(lastReached: FipsNodeBridgeClient.lastReached)) }
        guard let out = BunkerURI.withMeshRelay(link, meshRelay: port.ws) else { throw Failure.brokenLink }
        // Changed: a live session still points at an old port and must log in again.
        return (out, port.changed)
    }

    /// Some signer has a port to look after.
    nonisolated static var holdsPorts: Bool { !ports.isEmpty }

    /// Back at the front: reopens the ports iOS closed while the app was
    /// suspended. The signers that must log in again (their port number
    /// changed, and their Go session is closed). Call it off the main thread.
    nonisolated static func reviveAll() -> [String] { ports.reviveAll() }

    /// The signer's session is gone (sign-out, or a dropped session): close its proxy.
    nonisolated static func release(signer: String) { ports.release(signer) }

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
