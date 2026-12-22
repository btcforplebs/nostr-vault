import XCTest
@testable import MediaLogic

/// The §1.5 table (PLANS/MESHIGN_FIPS_LOGIN_SPEC) driven by a fake FIPS Node
/// bridge speaking plain v1 (no pairing, no app key, no session), set to
/// each failure the table names.
final class FipsSignerStateTests: XCTestCase {
    static let nodeNpub = "npub1rv00xuwn8fh4z6gls54aaksjfwfupftajfwckaevwfz5cn59jl9s2a0w9t"
    /// The signer on another device.
    static let farNpub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"
    static let token = "00112233445566778899aabbccddeeff"
    static let proof = "ffeeddccbbaa99887766554433221100"

    /// A fake bridge on :4240.
    final class FakeNode {
        enum Mode { case off, ok, noService, farUnreachable, busy, mac, garbage, otherOp, duplicateKey }
        var mode: Mode
        var sent: [[String: Any]] = []
        init(_ mode: Mode) { self.mode = mode }

        func ask(_ d: Data) throws -> Data {
            let o = try XCTUnwrap(FipsNodeBridge.strictObject(d))
            sent.append(o)
            let npub = o["npub"] as? String ?? "", port = o["port"] as? Int ?? 0
            func reply(_ r: [String: Any]) -> Data {
                FipsNodeBridge.body(r.merging(["v": 1, "op": "stream", "npub": npub, "port": port]) { a, _ in a })
            }
            switch mode {
            case .off: throw FipsNodeBridge.Failure.noReply
            case .garbage: return Data("{\"v\":1,\"op\":\"stream\",\"ok\":\"stream\"}".utf8)
            case .otherOp: return reply(["op": "status", "ok": "stream", "local": 41234, "token": FipsSignerStateTests.token,
                                         "proof": FipsSignerStateTests.proof])
            case .duplicateKey:
                return Data(#"{"v":1,"op":"stream","ok":"stream","local":41234,"local":1,"token":"\#(FipsSignerStateTests.token)","proof":"\#(FipsSignerStateTests.proof)"}"#.utf8)
            case .noService where npub == FipsSignerStateTests.nodeNpub:
                return reply(["error": "no_service", "message": "nothing serves that port"])
            case .farUnreachable where npub != FipsSignerStateTests.nodeNpub:
                return reply(["error": "not_connected", "message": "no route"])
            case .busy: return reply(["error": "refused", "message": "too many streams"])
            case .mac: return reply(["error": "unsupported", "message": "this node offers no streams"])
            default:
                return reply(["ok": "stream", "local": 41234, "token": FipsSignerStateTests.token, "proof": FipsSignerStateTests.proof])
            }
        }
    }

    let last = Date(timeIntervalSince1970: 1_797_528_000)

    func reach(_ mode: FakeNode.Mode, signer: String = nodeNpub, installed: Bool = true)
        -> (FipsSignerState, FipsNodeBridge.StreamGrant?, FakeNode) {
        let node = FakeNode(mode)
        let (s, g) = FipsSignerStateLogic.reach(ask: node.ask, signerNode: signer, port: 4846,
                                                installed: installed, lastReached: last)
        return (s, g, node)
    }

    func testSamePhoneHairpinIsReady() {
        let (s, g, node) = reach(.ok)
        XCTAssertEqual(s, .ready)
        XCTAssertEqual(g, .init(local: 41234, token: Self.token, proof: Self.proof))
        XCTAssertEqual(node.sent.count, 1, "one v1 request: no hello, no auth")
        XCTAssertEqual(node.sent.first?["npub"] as? String, Self.nodeNpub, "stream to this phone's node itself")
        XCTAssertEqual(node.sent.first?["port"] as? Int, 4846)
        XCTAssertEqual(s.signing, .on)
    }

    func testOtherDeviceStreamsToItsNode() {
        let (s, _, node) = reach(.ok, signer: Self.farNpub)
        XCTAssertEqual(s, .ready)
        XCTAssertEqual(node.sent.first?["npub"] as? String, Self.farNpub)
    }

    /// The request is plain v1: no app key, no sid, no MAC.
    func testRequestIsPlainV1() throws {
        let d = FipsNodeBridge.streamRequest(npub: Self.nodeNpub, port: 4846)
        XCTAssertEqual(String(decoding: d, as: UTF8.self),
                       #"{"app":"Nostr Vault","npub":"\#(Self.nodeNpub)","op":"stream","port":4846,"v":1}"#)
        XCTAssertLessThanOrEqual(d.count, 512, "one bridge datagram")
    }

    /// Every row of the §1.5 table.
    func testTable() {
        let rows: [(FakeNode.Mode, String, Bool, FipsSignerState, String, FipsSignerState.Action)] = [
            (.off, Self.nodeNpub, false, .notInstalled, "Meshign signs through FIPS Node. Install FIPS Node.", .installFipsNode),
            (.off, Self.nodeNpub, true, .tunnelOff, "Turn on FIPS Node", .openFipsNode),
            (.mac, Self.nodeNpub, true, .tunnelOff, "Turn on FIPS Node", .openFipsNode),
            (.noService, Self.nodeNpub, true, .noService, "Open Meshign to set up your signer", .openMeshign),
            (.farUnreachable, Self.farNpub, true, .unreachable(lastReached: last),
             "Can't reach your signer over the mesh. Last reached 12:04.", .retry),
            (.busy, Self.nodeNpub, true, .unreachable(lastReached: last),
             "Can't reach your signer over the mesh. Last reached 12:04.", .retry),
        ]
        for (mode, signer, installed, want, text, action) in rows {
            let (s, g, _) = reach(mode, signer: signer, installed: installed)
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

    /// A reply that isn't a whole `stream` grant is never used.
    func testBadRepliesAreNotTrusted() {
        for mode in [FakeNode.Mode.garbage, .otherOp, .duplicateKey] {
            let (s, g, _) = reach(mode)
            XCTAssertEqual(s, .unreachable(lastReached: last), "\(mode)")
            XCTAssertNil(g, "\(mode)")
        }
        func grant(_ o: [String: Any]) -> FipsNodeBridge.StreamGrant? {
            var r: [String: Any] = ["v": 1, "op": "stream", "ok": "stream", "local": 41234, "token": Self.token, "proof": Self.proof]
            r.merge(o) { _, b in b }
            return try? FipsNodeBridge.streamGrant(FipsNodeBridge.body(r))
        }
        XCTAssertNotNil(grant([:]))
        XCTAssertNil(grant(["v": 2]), "not v1")
        XCTAssertNil(grant(["local": 0]))
        XCTAssertNil(grant(["local": 70000]))
        XCTAssertNil(grant(["local": true]), "a bool is not a port")
        XCTAssertNil(grant(["token": "00112233"]))
        XCTAssertNil(grant(["proof": Self.proof.uppercased()]))
    }

    func testBackoff() {
        XCTAssertEqual((1...8).map(FipsSignerStateLogic.backoff), [2, 4, 8, 16, 32, 60, 60, 60])
        XCTAssertTrue(FipsSignerState.unreachable(lastReached: nil).retriesOnTimer)
        XCTAssertTrue(FipsSignerState.tunnelOff.retriesOnForeground)
        XCTAssertFalse(FipsSignerState.tunnelOff.retriesOnTimer)
        XCTAssertFalse(FipsSignerState.ready.retriesOnForeground)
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
