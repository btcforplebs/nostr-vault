import XCTest
@testable import MediaLogic

/// NV's checked link to FIPS Node: fips-apple BridgeV2Vectors.json `hello`.
final class FipsNodeLinkLogicTests: XCTestCase {
    private let node = "npub1rv00xuwn8fh4z6gls54aaksjfwfupftajfwckaevwfz5cn59jl9s2a0w9t"
    private let nodeX = "1b1ef371d33a6f51691f852bdeda124b93c0a57d925d8b772c72454c4e8597cb"
    private let app = "6f49de2607323a327d70a5abd966f67c6471e8d91b0a1febf7b84ee213935e71"
    private let nc = "000102030405060708090a0b0c0d0e0f"
    private let digest = "933b8519ca55815ba9b4f39a0e2fefbe08fb20cc8b7d146634c24d10d76a827c"
    private let sig = "37938547e2292e6c325ba506e7ce19c5e1557a428b364871610cdf8f118f0e00332dbb275a4cfbd09e9413c6704c396f69e070243a1200f0151204e327e3f2c2"
    private var reply: Data {
        Data(#"{"v":2,"op":"hello","ok":"hello","api":1,"node":"\#(node)","run":"5e1d0c0b0a090807","ns":"f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff","sig":"\#(sig)"}"#.utf8)
    }
    private func d(_ h: String) -> Data { FipsNodeLinkLogic.unhex(h, bytes: h.count / 2)! }

    /// Stands in for BIP-340: true only for the vector's key, digest and sig,
    /// so the digest NV builds must be the bridge's byte for byte.
    private func vectorVerify(_ x: Data, _ dg: Data, _ s: Data) -> Bool {
        x == d(nodeX) && dg == d(digest) && s == d(sig)
    }

    func testVectorHelloNamesTheNode() {
        let h = FipsNodeLinkLogic.check(reply, nc: d(nc), app: d(app), pinned: nil, verify: vectorVerify)
        XCTAssertEqual(h, .node(node))
        XCTAssertEqual(FipsNodeLinkLogic.check(reply, nc: d(nc), app: d(app), pinned: node, verify: vectorVerify), .node(node))
    }

    func testBadSignatureOrOtherChallengeProvesNothing() {
        XCTAssertNil(FipsNodeLinkLogic.check(reply, nc: d(nc), app: d(app), pinned: nil, verify: { _, _, _ in false }))
        let otherNc = "ff0102030405060708090a0b0c0d0e0f"
        XCTAssertNil(FipsNodeLinkLogic.check(reply, nc: d(otherNc), app: d(app), pinned: nil, verify: vectorVerify),
                     "a reply to another hello (replayed) is refused")
        let unsigned = Data(#"{"v":1,"op":"status","ok":"status","npub":"\#(node)","address":"fd00::1"}"#.utf8)
        XCTAssertNil(FipsNodeLinkLogic.check(unsigned, nc: d(nc), app: d(app), pinned: nil, verify: { _, _, _ in true }),
                     "an unsigned status never names the node")
    }

    /// hello_reject[0]: a squatter's valid signature by another key.
    func testSquatterIsNotYours() {
        let other = "npub18deueyq8z9g7gmfktceftfg60ykdfp432rqqappzunhh40xylxsq59tccj"
        XCTAssertEqual(FipsNodeLinkLogic.check(reply, nc: d(nc), app: d(app), pinned: other, verify: vectorVerify),
                       .notYours(node))
    }

    func testErrors() {
        let api = Data(#"{"v":2,"op":"hello","error":"api_level","min":1,"max":1}"#.utf8)
        let stopped = Data(#"{"v":2,"op":"hello","error":"node_stopped"}"#.utf8)
        XCTAssertEqual(FipsNodeLinkLogic.check(api, nc: d(nc), app: d(app), pinned: nil, verify: vectorVerify), .tooOld)
        XCTAssertEqual(FipsNodeLinkLogic.check(stopped, nc: d(nc), app: d(app), pinned: nil, verify: vectorVerify), .stopped)
    }

    func testRequestCarriesNameAndChallenge() throws {
        let req = try XCTUnwrap(FipsNodeLinkLogic.request(app: d(app), nc: d(nc)))
        let o = try XCTUnwrap(try JSONSerialization.jsonObject(with: req) as? [String: Any])
        XCTAssertEqual(o["v"] as? Int, 2)
        XCTAssertEqual(o["op"] as? String, "hello")
        XCTAssertEqual(o["api"] as? Int, 1)
        XCTAssertEqual(o["name"] as? String, "Nostr Vault")
        XCTAssertEqual(o["nc"] as? String, nc)
        XCTAssertEqual(o["app"] as? String, "npub1dayaufs8xgarylts5k4ajehk03j8r6xerv9pl6lhhp8wyyuntecs0sa74d")
        XCTAssertLessThanOrEqual(req.count, 512, "the bridge drops v2 requests over 512 bytes")
        XCTAssertNil(FipsNodeLinkLogic.request(app: Data(count: 31), nc: d(nc)))
    }

    /// Connected only when a utun holds the address the node's npub derives.
    func testStateNeedsTheNodesOwnTunnel() throws {
        let own = try XCTUnwrap(FipsNodeRouteLogic.fipsAddress(npub: node))
        let held = FipsNodeLinkLogic.state(.node(node), interfaces: [("en0", "fe80::1"), ("utun4", own)])
        XCTAssertEqual(held, .connected(npub: node, address: own))
        XCTAssertEqual(FipsNodeLinkLogic.label(held), "Connected to FIPS Node")
        XCTAssertEqual(FipsNodeLinkLogic.state(.node(node), interfaces: [("utun4", "fd00::1")]), .noTunnel,
                       "another fd on a utun is not this node's tunnel")
        XCTAssertEqual(FipsNodeLinkLogic.state(.node(node), interfaces: [("en0", own)]), .noTunnel,
                       "the address on a LAN interface is not the tunnel")
        XCTAssertEqual(FipsNodeLinkLogic.state(nil, interfaces: [("utun4", own)]), .off)
        XCTAssertEqual(FipsNodeLinkLogic.state(.notYours(node), interfaces: [("utun4", own)]), .notYours(node))
    }
}
