import Foundation

/// Sign-in to a FIPS-only NIP-46 signer (Clave FIPS): a bunker link with
/// `fips=<node npub>` instead of a relay, and either `fips_port=<mesh port>`
/// (the node is found by its npub over the mesh) or `fips_addr=<ip:port>`
/// (older links: the node is dialed there, signer on mesh port 80).
///
/// The link is reached through this app's FIPS engine (libnvfips,
/// `NvFipsSignerIngressPort`, no Nostr), and Go logs in with the loopback URL
/// of that mesh path as its only "relay". No relay is ever dialed for the signer.
///
/// If no engine is running (Mesh is off), one is started for the signer
/// alone, with Nostr off and a throwaway node key; for a link with no
/// address it also peers with the fixed public seeds, which is how a node
/// is found by npub without Nostr. The mesh service stops it
/// before starting its own (`yieldEngine`), and the next sign-in or app
/// return reaches the signer again on the new engine.
enum FipsSignerLink {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var ownsEngine = false
    /// The signer-only engine was started with the public seeds.
    nonisolated(unsafe) private static var ownsSeeds = false
    /// The mesh URL Go was last given, per signer session key.
    nonisolated(unsafe) private static var given: [String: String] = [:]
    /// Sign-ins still finding their signer through this app's engine.
    nonisolated(unsafe) private static var lookups = 0

    enum Failure: Error, LocalizedError {
        case engine(Int32)
        case unreachable(Int32)
        case brokenLink
        var errorDescription: String? {
            switch self {
            case .brokenLink:
                return "This FIPS signer link is broken. Copy a new one from the signer app."
            case .engine(let rc): return "The FIPS mesh did not start (\(rc))."
            case .unreachable(let rc) where rc == -10:
                return "Could not join the FIPS mesh to find the signer (\(rc)). Check this device's internet, then try again."
            case .unreachable(let rc): return "Could not reach the signer over FIPS (\(rc)). Open the signer app on a device on the same network."
            }
        }
    }

    /// The link Go logs in with: unchanged for a relay link; for a FIPS link,
    /// the same link with its relay set to the mesh path. Blocks for up to
    /// ~10 s per address: call it off the main thread.
    nonisolated static func goLink(for link: String, installed: Bool = true) throws -> (link: String, pathChanged: Bool) {
        guard let info = BunkerURI.parse(link), info.isFips else {
            // A FIPS link that does not parse is refused, never handed to Go
            // as it is: it may also carry a relay= (Tron's audit N6).
            if BunkerURI.namesFips(link) { throw Failure.brokenLink }
            return (link, false)
        }
        // FIPS Node running: through its bridge (spec L5). Otherwise this
        // app's own engine, below.
        if let viaNode = try FipsNodeSignerRoute.goLink(for: link, info: info, installed: installed) { return viaNode }
        lock.lock(); lookups += 1; lock.unlock()
        defer { lock.lock(); lookups -= 1; lock.unlock() }
        let url = try ingress(node: info.fipsNode, addrs: info.fipsAddrs, port: info.fipsPort)
        guard let ws = websocketURL(base: url),
              let out = BunkerURI.withMeshRelay(link, meshRelay: ws) else { throw Failure.unreachable(-1) }
        // Given before `lookups` drops: `releaseCancelled` always sees one of them.
        lock.lock(); defer { lock.unlock() }
        // A new path (first sign-in, or the engine restarted): a live session
        // still points at the old loopback port and must log in again.
        let changed = given[info.signerPubkey] != ws
        given[info.signerPubkey] = ws
        return (out, changed)
    }

    /// The mesh service is about to start its own engine: stop the
    /// signer-only one first, or its (Nostr off) options would stay.
    nonisolated static func yieldEngine() {
        lock.lock()
        let mine = ownsEngine
        ownsEngine = false
        if mine { given.removeAll(); ownsSeeds = false }
        lock.unlock()
        if mine { NvFipsStop() }
    }

    /// The signer's session is gone (sign-out, or a dropped session): forget
    /// its mesh path, and stop the signer-only engine once no signer uses it.
    /// An engine the mesh service started is never stopped here.
    nonisolated static func release(signer: String) {
        FipsNodeSignerRoute.release(signer: signer)
        lock.lock()
        given.removeValue(forKey: signer)
        let stop = ownsEngine && given.isEmpty
        if stop { ownsEngine = false; ownsSeeds = false }
        lock.unlock()
        if stop { NvFipsStop() }
    }

    /// A sign-in cancelled before it logged in, to a signer nothing here
    /// uses: as `release`, but another sign-in still finding its signer keeps
    /// the engine. Stopped under the lock, so a sign-in that starts now waits
    /// and then starts its own.
    nonisolated static func releaseCancelled(signer: String) {
        FipsNodeSignerRoute.release(signer: signer)
        lock.lock(); defer { lock.unlock() }
        given.removeValue(forKey: signer)
        guard ownsEngine, given.isEmpty, lookups == 0 else { return }
        ownsEngine = false
        ownsSeeds = false
        NvFipsStop()
    }

    // MARK: - Engine

    nonisolated private static func ingress(node: String, addrs: [String], port: UInt16) throws -> String {
        let byNpub = addrs.isEmpty
        try ensureEngine(seeds: byNpub)
        let addrsJSON = (try? JSONSerialization.data(withJSONObject: addrs)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        var out: UnsafeMutablePointer<CChar>?
        var rc: Int32 = -5
        // The node may still be taking the link: a few tries, as the engine's
        // own reads do. Found by npub, a fresh engine first needs a place in
        // the tree (-10): wait for it, up to ~20 s.
        let deadline = Date().addingTimeInterval(byNpub ? 20 : 0)
        var attempt = 0
        while true {
            rc = NvFipsSignerIngressPort(node, addrsJSON, port, &out)
            if rc == 0 { break }
            attempt += 1
            let more = attempt < 4 || (rc == -10 && Date() < deadline)
            if !more { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard rc == 0, let out else { throw Failure.unreachable(rc) }
        defer { NvFipsFreeString(out) }
        // Never log this: the path holds the token that keeps other apps out.
        return String(cString: out)
    }

    nonisolated private static func ensureEngine(seeds: Bool) throws {
        lock.lock()
        // The signer-only engine started for an addressed link has no seeds:
        // a link found by npub needs them, so start it again with them.
        let restart = ownsEngine && seeds && !ownsSeeds
        if restart { ownsEngine = false; given.removeAll() }
        lock.unlock()
        if restart { NvFipsStop() }
        if engineRunning() { return }
        guard let raw = NvFipsGenerateNsec() else { throw Failure.engine(-1) }
        let nsec = String(cString: raw)
        NvFipsFreeString(raw)
        let rc = NvFipsStart(nsec, startOptions(seeds: seeds))
        guard rc == 0 else { throw Failure.engine(rc) }
        lock.lock(); ownsEngine = true; ownsSeeds = seeds; lock.unlock()
    }

    /// The signer-only engine's options: Nostr always off; the public seeds
    /// (fixed addresses) only when the signer must be found by npub.
    nonisolated static func startOptions(seeds: Bool) -> String {
        seeds ? #"{"nostr_off":true,"public_seeds":true}"# : #"{"nostr_off":true}"#
    }

    nonisolated private static func engineRunning() -> Bool {
        guard let raw = NvFipsStatusJSON() else { return false }
        defer { NvFipsFreeString(raw) }
        let json = try? JSONSerialization.jsonObject(with: Data(String(cString: raw).utf8)) as? [String: Any]
        return json?["running"] as? Bool == true
    }

    /// `http://127.0.0.1:<port>/<token>` → `ws://127.0.0.1:<port>/<token>`.
    nonisolated static func websocketURL(base: String) -> String? {
        guard base.hasPrefix("http://") else { return nil }
        return "ws://" + base.dropFirst("http://".count)
    }
}
