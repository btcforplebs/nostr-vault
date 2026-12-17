import XCTest
import CryptoKit
@testable import MediaLogic

/// The §1.5 table (PLANS/MESHIGN_FIPS_LOGIN_SPEC) driven by a fake FIPS Node
/// bridge: a node that speaks bridge v2 with stand-in curve operations, set
/// to each failure the table names.
final class FipsSignerStateTests: XCTestCase {
    static let nodeNpub = "npub1rv00xuwn8fh4z6gls54aaksjfwfupftajfwckaevwfz5cn59jl9s2a0w9t"
    static let appNpub = "npub1dayaufs8xgarylts5k4ajehk03j8r6xerv9pl6lhhp8wyyuntecs0sa74d"
    static let copycatNpub = "npub18deueyq8z9g7gmfktceftfg60ykdfp432rqqappzunhh40xylxsq59tccj"
    /// The signer on another device.
    static let farNpub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"

    // Stand-in curve: a "signature" only the key's owner (or this fake) makes.
    static func sign(_ x: Data, _ digest: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: digest, using: SymmetricKey(data: SHA256.hash(data: Data("fake".utf8) + x)))) + Data(count: 32)
    }
    static func verify(_ x: Data, _ d: Data, _ s: Data) -> Bool { sign(x, d) == s }
    static func shared(_ a: Data, _ b: Data) -> Data { Data(SHA256.hash(data: a.lexicographicallyPrecedes(b) ? a + b : b + a)) }

    /// A fake bridge on :4240.
    final class FakeNode {
        enum Mode { case off, ok, squatter, unpaired, noService, farUnreachable, oldApi, garbage }
        var mode: Mode
        var paired: Set<String> = [FipsSignerStateTests.appNpub]
        var sessions: [String: (kApp: SymmetricKey, kNode: SymmetricKey, seq: Int)] = [:]
        var streams: [(String, Int)] = []
        var sent: [String] = []
        init(_ mode: Mode) { self.mode = mode }

        var me: String { mode == .squatter ? FipsSignerStateTests.copycatNpub : FipsSignerStateTests.nodeNpub }

        func ask(_ d: Data) throws -> Data {
            sent.append(String(decoding: d, as: UTF8.self))
            if mode == .off { throw FipsBridgeV2Client.Failure.noReply }
            if mode == .garbage { return Data("{\"v\":2,\"op\":\"hello\",\"ok\":\"hello\"}".utf8) }
            let meX = FipsBridgeV2.key(npub: me)!
            if let (body, mac) = FipsBridgeV2.unseal(d) {
                guard let sid = FipsBridgeV2.scanSid(body), let s = sessions[sid], FipsBridgeV2.macOK(body, mac, key: s.kApp),
                      let o = FipsBridgeV2.strictObject(body), let seq = FipsBridgeV2.int(o["seq"]), seq > s.seq
                else { throw FipsBridgeV2Client.Failure.noReply }
                sessions[sid]!.seq = seq
                var r: [String: Any] = ["v": 2, "op": o["op"]!, "sid": sid, "seq": seq]
                let npub = o["npub"] as! String, port = o["port"] as! Int
                streams.append((npub, port))
                if mode == .noService, npub == me { r["error"] = "no_service" }
                else if mode == .farUnreachable, npub != me { r["error"] = "EHOSTUNREACH" }
                else { r.merge(["ok": "stream", "npub": npub, "port": port, "local": 41234,
                                "token": "00112233445566778899aabbccddeeff", "proof": "ffeeddccbbaa99887766554433221100"]) { a, _ in a } }
                return FipsBridgeV2.seal(FipsBridgeV2.body(r), key: s.kNode)
            }
            let o = FipsBridgeV2.strictObject(d)!
            let app = o["app"] as! String, appX = FipsBridgeV2.key(npub: app)!
            let nc = FipsBridgeV2.unhex(o["nc"] as! String, bytes: 16)!
            let ns = Data(SHA256.hash(data: nc + Data("ns".utf8))).prefix(16)
            switch o["op"] as! String {
            case "hello":
                if mode == .oldApi { return FipsBridgeV2.body(["v": 2, "op": "hello", "error": "api_level", "min": 2, "max": 2]) }
                return FipsBridgeV2.body(["v": 2, "op": "hello", "ok": "hello", "api": 1, "node": me, "run": "5e1d0c0b0a090807",
                                          "ns": FipsBridgeV2.hex(ns),
                                          "sig": FipsBridgeV2.hex(FipsSignerStateTests.sign(meX, FipsBridgeV2.helloDigest(nc: nc, ns: ns, app: appX)))])
            default: // auth
                let sig = FipsBridgeV2.unhex(o["sig"] as! String, bytes: 64)!
                guard FipsSignerStateTests.verify(appX, FipsBridgeV2.authDigest(ns: ns, nc: nc, node: meX), sig) else {
                    return FipsBridgeV2.body(["v": 2, "op": "auth", "error": "bad_proof"])
                }
                guard mode != .unpaired, paired.contains(app) else {
                    return FipsBridgeV2.body(["v": 2, "op": "auth", "error": "not_paired", "message": "this app key is not paired"])
                }
                let sid = o["sid"] as! String
                let k = FipsBridgeV2.sessionKeys(shared: FipsSignerStateTests.shared(appX, meX), nc: nc, ns: ns)
                sessions[sid] = (k.app, k.node, 0)
                return FipsBridgeV2.seal(FipsBridgeV2.body(["v": 2, "op": "auth", "ok": "auth", "sid": sid, "seq": 0, "ttl_s": 600]), key: k.node)
            }
        }
    }

    func client(_ node: FakeNode) -> FipsBridgeV2Client {
        let x = FipsBridgeV2.key(npub: Self.appNpub)!
        let keys = FipsBridgeV2Client.AppKeys(
            npub: Self.appNpub, x: x,
            signAuth: { msg in msg.count == 64 ? Self.sign(x, FipsBridgeV2.sha256(FipsBridgeV2.tagApp, msg)) : nil },
            ecdh: { Self.shared(x, $0) }, verify: Self.verify)
        return FipsBridgeV2Client(keys: keys, ask: node.ask)
    }

    let last = Date(timeIntervalSince1970: 1_797_528_000)

    func reach(_ mode: FakeNode.Mode, pinned: String? = nodeNpub, signer: String = nodeNpub, installed: Bool = true)
        -> (FipsSignerState, FipsBridgeV2Client.StreamGrant?, FakeNode) {
        let node = FakeNode(mode)
        let (s, g) = FipsSignerStateLogic.reach(client(node), pinned: pinned, signerNode: signer, port: 4846,
                                                installed: installed, lastReached: last)
        return (s, g, node)
    }

    func testSamePhoneHairpinIsReady() {
        let (s, g, node) = reach(.ok)
        XCTAssertEqual(s, .ready)
        XCTAssertEqual(g, .init(local: 41234, token: "00112233445566778899aabbccddeeff", proof: "ffeeddccbbaa99887766554433221100"))
        XCTAssertEqual(node.streams.first?.0, Self.nodeNpub, "stream to the pinned node itself")
        XCTAssertEqual(node.streams.first?.1, 4846)
        XCTAssertEqual(s.signing, .on)
    }

    func testOtherDeviceStreamsToItsNode() {
        let (s, _, node) = reach(.ok, signer: Self.farNpub)
        XCTAssertEqual(s, .ready)
        XCTAssertEqual(node.streams.first?.0, Self.farNpub)
    }

    /// Every row of the §1.5 table.
    func testTable() {
        let rows: [(FakeNode.Mode, String?, String, Bool, FipsSignerState, String, FipsSignerState.Action)] = [
            (.off, Self.nodeNpub, Self.nodeNpub, false, .notInstalled,
             "Meshign signs through FIPS Node. Install FIPS Node.", .installFipsNode),
            (.off, Self.nodeNpub, Self.nodeNpub, true, .tunnelOff, "Turn on FIPS Node", .openFipsNode),
            (.unpaired, Self.nodeNpub, Self.nodeNpub, true, .notPaired, "Allow Nostr Vault in FIPS Node", .pair),
            (.ok, nil, Self.nodeNpub, true, .notPaired, "Allow Nostr Vault in FIPS Node", .pair),
            (.squatter, Self.nodeNpub, Self.nodeNpub, true, .wrongNode, "This isn't your FIPS Node.", .none),
            (.noService, Self.nodeNpub, Self.nodeNpub, true, .noService, "Open Meshign to set up your signer", .openMeshign),
            (.farUnreachable, Self.nodeNpub, Self.farNpub, true, .unreachable(lastReached: last),
             "Can't reach your signer over the mesh. Last reached 12:04.", .retry),
            (.oldApi, Self.nodeNpub, Self.nodeNpub, true, .needsUpdate, "Update FIPS Node to sign with Meshign", .installFipsNode),
        ]
        for (mode, pinned, signer, installed, want, text, action) in rows {
            let (s, g, _) = reach(mode, pinned: pinned, signer: signer, installed: installed)
            XCTAssertEqual(s, want, "\(mode)")
            XCTAssertNil(g, "\(mode): no stream")
            XCTAssertEqual(s.text(time: { _ in "12:04" }), text, "\(mode)")
            XCTAssertEqual(s.action, action, "\(mode)")
            XCTAssertNotEqual(s.signing, .on, "\(mode)")
        }
        XCTAssertEqual(FipsSignerState.waitingForApproval.text(), "Waiting for Meshign to approve")
        XCTAssertEqual(FipsSignerState.waitingForApproval.signing, .pending)
        XCTAssertEqual(FipsSignerState.unreachable(lastReached: nil).signing, .queued)
    }

    func testSquatterStopsBeforeAuthAndNeverRetries() {
        let (s, _, node) = reach(.squatter)
        XCTAssertEqual(node.sent.count, 1, "only the hello: no auth to a node that isn't ours")
        XCTAssertFalse(s.retriesOnTimer)
        XCTAssertFalse(s.retriesOnForeground)
    }

    func testABadHelloIsNotTrusted() {
        let (s, _, node) = reach(.garbage)
        XCTAssertEqual(s, .unreachable(lastReached: last))
        XCTAssertEqual(node.sent.count, 1)
    }

    func testBackoff() {
        XCTAssertEqual((1...8).map(FipsSignerStateLogic.backoff), [2, 4, 8, 16, 32, 60, 60, 60])
        XCTAssertTrue(FipsSignerState.unreachable(lastReached: nil).retriesOnTimer)
        XCTAssertTrue(FipsSignerState.tunnelOff.retriesOnForeground)
        XCTAssertFalse(FipsSignerState.tunnelOff.retriesOnTimer)
    }

    func testRepliesAreMacCheckedAndSeqBound() throws {
        let node = FakeNode(.ok)
        let c = client(node)
        var s = try c.connect(node: Self.nodeNpub)
        _ = try c.stream(&s, npub: Self.nodeNpub, port: 4846)
        // A reply sealed for another session, or replayed for an old seq, is refused.
        let replay = node.ask
        var c2 = c
        var once: Data?
        c2.ask = { d in let r = try replay(d); if once == nil { once = r }; return once! }
        var s2 = try c.connect(node: Self.nodeNpub)
        _ = try c2.stream(&s2, npub: Self.nodeNpub, port: 4846)
        XCTAssertThrowsError(try c2.stream(&s2, npub: Self.nodeNpub, port: 4846)) {
            XCTAssertEqual($0 as? FipsBridgeV2Client.Failure, .badReply, "old seq")
        }
    }

    func testQueueHoldsAtMost20AndTimesOut() {
        var q = FipsSignerQueue<Int>()
        let t = Date()
        for i in 0..<20 { XCTAssertTrue(q.hold(i, at: t)) }
        XCTAssertFalse(q.hold(20, at: t), "full")
        q.awaitingTap(3, at: t)
        XCTAssertTrue(q.anyAwaitingTap)
        XCTAssertEqual(q.expired(at: t + 29).count, 0)
        XCTAssertEqual(q.expired(at: t + 30).count, 19)
        XCTAssertEqual(q.expired(at: t + 119), [])
        XCTAssertEqual(q.expired(at: t + 120), [3])
    }
}
