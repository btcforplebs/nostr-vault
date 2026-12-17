import XCTest
import CryptoKit
@testable import MediaLogic

/// Bridge v2 client and pairing against the fips-apple L0 vectors
/// (Fixtures/FipsBridge/BridgeV2Vectors.json). BIP-340 and ECDH themselves
/// are libhaven's (haven-go fips_bridge_keys_test.go runs the same vectors);
/// here `verify` accepts exactly the triples the vectors say are valid.
final class FipsBridgeV2Tests: XCTestCase {
    static let v: [String: Any] = {
        let url = Bundle.module.url(forResource: "BridgeV2Vectors", withExtension: "json", subdirectory: "Fixtures/FipsBridge")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()
    func obj(_ k: String) -> [String: Any] { Self.v[k] as! [String: Any] }
    func h(_ s: Any?) -> Data { FipsBridgeV2.unhex(s as! String, bytes: (s as! String).count / 2)! }
    func key(_ name: String) -> [String: Any] { (Self.v["keys"] as! [String: Any])[name] as! [String: Any] }

    func testNpubKeysDecode() {
        for name in ["node", "app", "copycat"] {
            XCTAssertEqual(FipsBridgeV2.key(npub: key(name)["npub"] as! String), h(key(name)["x"]), name)
            XCTAssertEqual(FipsBridgeV2.npub(key: h(key(name)["x"])), key(name)["npub"] as? String)
        }
        XCTAssertNil(FipsBridgeV2.key(npub: (key("node")["npub"] as! String).uppercased()), "lowercase only")
        XCTAssertNil(FipsBridgeV2.key(npub: String((key("node")["npub"] as! String).dropLast()) + "q"), "checksum")
        XCTAssertNil(FipsBridgeV2.unhex("AB", bytes: 1), "uppercase hex refused")
    }

    func testDigestsAndSessionKeys() {
        let he = obj("hello"), au = obj("auth"), pa = obj("pair"), se = obj("session")
        let nodeX = h(key("node")["x"]), appX = h(key("app")["x"])
        XCTAssertEqual(FipsBridgeV2.helloDigest(nc: h(he["nc"]), ns: h(he["ns"]), app: appX), h(he["digest"]))
        XCTAssertEqual(FipsBridgeV2.authDigest(ns: h(he["ns"]), nc: h(he["nc"]), node: nodeX), h(au["digest"]))
        XCTAssertEqual(FipsBridgeV2.pairDigest(app: appX, n: h(pa["n"]), node: nodeX), h(pa["digest"]))
        // libhaven's kind-1 message is ns ‖ nc ‖ node; tag ‖ that is the auth preimage.
        XCTAssertEqual(FipsBridgeV2.tagApp + h(he["ns"]) + h(he["nc"]) + nodeX, h(au["preimage"]))
        let k = FipsBridgeV2.sessionKeys(shared: h(se["ecdh_x"]), nc: h(he["nc"]), ns: h(he["ns"]))
        XCTAssertEqual(k.app.withUnsafeBytes { Data($0) }, h(se["k_app"]))
        XCTAssertEqual(k.node.withUnsafeBytes { Data($0) }, h(se["k_node"]))
    }

    func sessionKeys() -> (app: SymmetricKey, node: SymmetricKey) {
        FipsBridgeV2.sessionKeys(shared: h(obj("session")["ecdh_x"]), nc: h(obj("hello")["nc"]), ns: h(obj("hello")["ns"]))
    }

    func testDatagramsSealAndUnsealByteExact() {
        let k = sessionKeys()
        for d in Self.v["datagrams"] as! [[String: Any]] {
            let key = d["dir"] as! String == "app" ? k.app : k.node
            let body = Data((d["body"] as! String).utf8), wire = Data((d["wire"] as! String).utf8)
            XCTAssertEqual(FipsBridgeV2.seal(body, key: key), wire, d["name"] as! String)
            let (b, mac) = FipsBridgeV2.unseal(wire)!
            XCTAssertEqual(b, body)
            XCTAssertEqual(mac, h(d["mac"]))
            XCTAssertTrue(FipsBridgeV2.macOK(b, mac, key: key))
            XCTAssertEqual(FipsBridgeV2.scanSid(b), obj("auth")["sid"] as? String)
        }
    }

    /// The receive order a node runs (and the client mirrors for replies).
    static func open(_ wire: Data, sessions: [String: SymmetricKey], lastSeq: inout [String: Int]) -> [String: Any]? {
        guard let (body, mac) = FipsBridgeV2.unseal(wire), let sid = FipsBridgeV2.scanSid(body),
              let k = sessions[sid], FipsBridgeV2.macOK(body, mac, key: k),
              let o = FipsBridgeV2.strictObject(body), o["sid"] as? String == sid,
              let seq = FipsBridgeV2.int(o["seq"]), seq > lastSeq[sid, default: 0] else { return nil }
        lastSeq[sid] = seq
        return o
    }

    func testRejectedDatagramsAreDropped() {
        let sid = obj("auth")["sid"] as! String
        for d in Self.v["datagram_reject"] as! [[String: Any]] {
            var last = [sid: 0]
            if (d["case"] as! String).hasPrefix("replayed") {
                let ok = (Self.v["datagrams"] as! [[String: Any]]).filter { $0["dir"] as? String == "app" }
                for g in ok { XCTAssertNotNil(Self.open(Data((g["wire"] as! String).utf8), sessions: [sid: sessionKeys().app], lastSeq: &last)) }
            }
            XCTAssertNil(Self.open(Data((d["wire"] as! String).utf8), sessions: [sid: sessionKeys().app], lastSeq: &last),
                         d["case"] as! String)
        }
    }

    func testStrictParserRefusesDuplicateKeys() {
        XCTAssertNotNil(FipsBridgeV2.strictObject(Data(#"{"a":1,"b":[1,{"c":2}]}"#.utf8)))
        XCTAssertNil(FipsBridgeV2.strictObject(Data(#"{"a":1,"a":2}"#.utf8)))
        XCTAssertNil(FipsBridgeV2.strictObject(Data(#"{"sid":"x","\u0073id":"y"}"#.utf8)), "escaped duplicate")
        XCTAssertNil(FipsBridgeV2.strictObject(Data(#"{"a":{"b":1,"b":1}}"#.utf8)), "nested duplicate")
        XCTAssertNil(FipsBridgeV2.strictObject(Data(#"{"a":1} x"#.utf8)), "trailing bytes")
    }

    // MARK: pairing (Step 2 + 4)

    func testPairLinkMatchesVector() {
        let pa = obj("pair")
        XCTAssertEqual(FipsNodePairingLogic.pairURL(app: key("app")["npub"] as! String, n: pa["n"] as! String)?.absoluteString,
                       pa["request_url"] as? String)
        XCTAssertNil(FipsNodePairingLogic.pairURL(app: "npub1nope", n: pa["n"] as! String))
    }

    /// Valid only for the triples the vectors sign (the node's and the copycat's pair sigs).
    func vectorVerify(_ x: Data, _ digest: Data, _ sig: Data) -> Bool {
        let pa = obj("pair"), appX = h(key("app")["x"]), n = h(pa["n"])
        let copy = (Self.v["pair_reject"] as! [[String: Any]])[0]["return_url"] as! String
        let copySig = h(URLComponents(string: copy)!.queryItems!.first { $0.name == "sig" }!.value)
        let valid: [(Data, Data, Data)] = [
            (h(key("node")["x"]), h(pa["digest"]), h(pa["sig"])),
            (h(key("copycat")["x"]), FipsBridgeV2.pairDigest(app: appX, n: n, node: h(key("copycat")["x"])), copySig),
        ]
        return valid.contains { $0 == (x, digest, sig) }
    }

    func testReturnLinkPinRule() {
        let pa = obj("pair"), appX = h(key("app")["x"]), t = Date(timeIntervalSince1970: 1_797_528_000)
        func pending(_ n: String? = nil) -> FipsNodePairingLogic.Pending? {
            .init(n: n ?? pa["n"] as! String, expectNode: pa["expect_node"] as! String, created: t)
        }
        var p = pending()
        XCTAssertEqual(FipsNodePairingLogic.handleReturn(URL(string: pa["return_url"] as! String)!, pending: &p, appX: appX,
                                                        now: t + 10, verify: vectorVerify), .pin(pa["expect_node"] as! String))
        XCTAssertNil(p, "single use")
        for r in Self.v["pair_reject"] as! [[String: Any]] {
            var p = r.keys.contains("pending_n") ? (r["pending_n"] as? String).flatMap { pending($0) } : pending()
            let want: FipsNodePairingLogic.ReturnResult = r["result"] as! String == "reject" ? .reject : .ignore
            XCTAssertEqual(FipsNodePairingLogic.handleReturn(URL(string: r["return_url"] as! String)!, pending: &p, appX: appX,
                                                            now: t + 10, verify: vectorVerify), want, r["case"] as! String)
            if want == .reject { XCTAssertEqual(r["message"] as? String, FipsNodePairingLogic.rejectMessage) }
        }
        var late = pending()
        XCTAssertEqual(FipsNodePairingLogic.handleReturn(URL(string: pa["return_url"] as! String)!, pending: &late, appX: appX,
                                                        now: t + 301, verify: vectorVerify), .ignore, "5 min")
        var dup = pending()
        XCTAssertEqual(FipsNodePairingLogic.handleReturn(URL(string: (pa["return_url"] as! String) + "&node=npub1x")!,
                                                        pending: &dup, appX: appX, now: t + 1, verify: vectorVerify), .ignore,
                       "a repeated key is a broken link")
    }
}
