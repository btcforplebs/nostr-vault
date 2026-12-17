import Foundation
import CryptoKit

/// Nostr Vault's side of FIPS Node bridge v2: `hello`, `auth`, then
/// MAC'd session requests (`stream` for the signer door).
///
/// Pure: the datagram exchange (`ask`) and the app key's curve operations
/// (`keys`) are injected, so the §1.5 states can be driven by a fake bridge
/// in MediaLogicTests. The app wires `ask` to UDP 127.0.0.1:4240 and `keys`
/// to libhaven (`FipsNodePairing`). Blocking: call it off the main thread.
struct FipsBridgeV2Client {
    /// The app key's operations. The app key is NV's own per-install key for
    /// FIPS Node, never the account key or the NIP-46 client key.
    struct AppKeys {
        var npub: String
        var x: Data
        /// libhaven FipsBridgeSignC kind 1: `ns ‖ nc ‖ node` (64 bytes) → 64-byte
        /// BIP-340 sig over SHA256("fipsnode-bridge/1/app" ‖ msg). Nothing else.
        var signAuth: (Data) -> Data?
        /// The ECDH x-coordinate with the node's x-only key.
        var ecdh: (Data) -> Data?
        /// BIP-340 verify: (x, 32-byte digest, sig).
        var verify: (Data, Data, Data) -> Bool
    }

    enum Failure: Error, Equatable {
        /// Nothing answered on :4240 in time: FIPS Node is off or not installed.
        case noReply
        /// An answer that isn't a well-formed, correctly signed or MAC'd reply.
        case badReply
        /// The bridge proved a different node key than the pinned one. Stop; no retry.
        case notYourNode(String)
        /// A named refusal (`not_paired`, `bad_proof`, `api_level`,
        /// `no_service`, `EHOSTUNREACH`, `ETIMEDOUT`, `node_stopped`, …).
        case refused(String)
    }

    struct Hello: Equatable {
        let node: String
        let run: String
        let nc: Data
        let ns: Data
    }

    struct Session {
        let node: String
        let run: String
        let sid: String
        let kApp: SymmetricKey
        let kNode: SymmetricKey
        let opened: Date
        var seq = 0
        /// `ttl_s` is 600 from `auth`; a little early so a request never races it.
        func live(at now: Date) -> Bool { now.timeIntervalSince(opened) < 590 }
    }

    /// The reply to `stream`: connect to `127.0.0.1:local` within 10 s, send
    /// `token\n`, expect `proof\n`.
    struct StreamGrant: Equatable {
        let local: UInt16
        let token: String
        let proof: String
    }

    var keys: AppKeys
    /// Send one datagram to the bridge and return its one reply; throws
    /// `Failure.noReply` on timeout.
    var ask: (Data) throws -> Data
    var random: (Int) -> Data = FipsBridgeV2.randomBytes
    var now: () -> Date = Date.init

    /// `hello`: the node's npub, its signature checked. Answered paired or not.
    /// `expect` (the pinned node, or `expect_node` while pairing) turns a
    /// different key into `notYourNode`.
    func hello(expect: String? = nil) throws -> Hello {
        let nc = random(16)
        let req = FipsBridgeV2.body(["v": 2, "op": "hello", "api": FipsBridgeV2.api, "app": keys.npub,
                                     "nc": FipsBridgeV2.hex(nc)])
        guard let o = FipsBridgeV2.strictObject(try ask(req)), o["op"] as? String == "hello" else { throw Failure.badReply }
        if let e = o["error"] as? String { throw Failure.refused(e) }
        guard o["ok"] as? String == "hello",
              let node = o["node"] as? String, let nodeX = FipsBridgeV2.key(npub: node), nodeX != keys.x,
              let run = o["run"] as? String, !run.isEmpty,
              let ns = (o["ns"] as? String).flatMap({ FipsBridgeV2.unhex($0, bytes: 16) }),
              let sig = (o["sig"] as? String).flatMap({ FipsBridgeV2.unhex($0, bytes: 64) }),
              keys.verify(nodeX, FipsBridgeV2.helloDigest(nc: nc, ns: ns, app: keys.x), sig)
        else { throw Failure.badReply }
        if let expect, expect != node { throw Failure.notYourNode(node) }
        return Hello(node: node, run: run, nc: nc, ns: ns)
    }

    /// `hello` + `auth` with `node` (the pinned npub, or `expect_node` when
    /// link B never came: `ok` then means paired).
    func connect(node: String) throws -> Session {
        let h = try hello(expect: node)
        guard let nodeX = FipsBridgeV2.key(npub: h.node),
              let sig = keys.signAuth(h.ns + h.nc + nodeX), sig.count == 64,
              let shared = keys.ecdh(nodeX), shared.count == 32 else { throw Failure.badReply }
        let sid = FipsBridgeV2.hex(random(8))
        let req = FipsBridgeV2.body(["v": 2, "op": "auth", "sid": sid, "app": keys.npub, "nc": FipsBridgeV2.hex(h.nc),
                                     "ns": FipsBridgeV2.hex(h.ns), "sig": FipsBridgeV2.hex(sig)])
        let d = try ask(req)
        let k = FipsBridgeV2.sessionKeys(shared: shared, nc: h.nc, ns: h.ns)
        if let (body, mac) = FipsBridgeV2.unseal(d) {
            guard FipsBridgeV2.macOK(body, mac, key: k.node), let o = FipsBridgeV2.strictObject(body),
                  o["ok"] as? String == "auth", o["sid"] as? String == sid else { throw Failure.badReply }
            return Session(node: h.node, run: h.run, sid: sid, kApp: k.app, kNode: k.node, opened: now())
        }
        guard let o = FipsBridgeV2.strictObject(d), o["op"] as? String == "auth",
              let e = o["error"] as? String else { throw Failure.badReply }
        throw Failure.refused(e)
    }

    /// One session request; the reply object, its MAC, sid and seq checked.
    /// A named `error` in a good reply throws `refused`.
    func request(_ session: inout Session, _ fields: [String: Any]) throws -> [String: Any] {
        session.seq += 1
        var o = fields
        o["v"] = 2; o["sid"] = session.sid; o["seq"] = session.seq
        let d = try ask(FipsBridgeV2.seal(FipsBridgeV2.body(o), key: session.kApp))
        guard let (body, mac) = FipsBridgeV2.unseal(d), FipsBridgeV2.scanSid(body) == session.sid,
              FipsBridgeV2.macOK(body, mac, key: session.kNode), let r = FipsBridgeV2.strictObject(body),
              r["sid"] as? String == session.sid, FipsBridgeV2.int(r["seq"]) == session.seq
        else { throw Failure.badReply }
        if let e = r["error"] as? String { throw Failure.refused(e) }
        return r
    }

    /// `stream` to `npub:port` (the pinned node itself hairpins to the local door).
    func stream(_ session: inout Session, npub: String, port: UInt16) throws -> StreamGrant {
        let r = try request(&session, ["op": "stream", "npub": npub, "port": Int(port)])
        guard r["ok"] as? String == "stream", let local = FipsBridgeV2.int(r["local"]), (1...65535).contains(local),
              let token = r["token"] as? String, FipsBridgeV2.unhex(token, bytes: 16) != nil,
              let proof = r["proof"] as? String, FipsBridgeV2.unhex(proof, bytes: 16) != nil
        else { throw Failure.badReply }
        return StreamGrant(local: UInt16(local), token: token, proof: proof)
    }
}
