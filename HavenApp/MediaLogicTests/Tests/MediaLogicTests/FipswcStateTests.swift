import XCTest
@testable import MediaLogic

/// The §2.7 table (PLANS/FIPSWC_SPEC_2026_12_18.md) and the door wire.
final class FipswcStateTests: XCTestCase {
    let W = "b889ff5b1513b641e2a139f661a661364979c5beee91842f8f0ef42ab558e9d4"
    let C = "1111111111111111111111111111111111111111111111111111111111111111"
    let ID = "2222222222222222222222222222222222222222222222222222222222222222"

    func testTableWords() {
        let at = { (_: Date) in "12:04" }
        XCTAssertEqual(FipswcState.nodeOff.text(time: at), "Turn on FIPS Node to reach Zeus")
        XCTAssertEqual(FipswcState.zeusAsleep.text(time: at), "Zeus isn't answering. Open Zeus to wake it.")
        XCTAssertEqual(FipswcState.unreachable(lastReached: Date()).text(time: at),
                       "Can't reach Zeus over the mesh. Last reached 12:04.")
        XCTAssertEqual(FipswcState.unreachable(lastReached: nil).text(time: at), "Can't reach Zeus over the mesh.")
        XCTAssertEqual(FipswcState.revoked.text(time: at), "Zeus turned this connection off")
    }

    func testPayOnlyWhenReachable() {
        XCTAssertTrue(FipswcState.ready.paysOn)
        for s in [FipswcState.nodeOff, .notInstalled, .zeusAsleep, .unreachable(lastReached: nil), .revoked] {
            XCTAssertFalse(s.paysOn, "\(s)")
        }
    }

    func testRevokedOpensConnectionSettings() {
        // Revoked: "Paste a new link" goes to Connection & backup.
        XCTAssertTrue(FipswcState.revoked.opensConnectionSettings)
        XCTAssertEqual(FipswcState.revoked.actionTitle, "Paste a new link")
        for s in [FipswcState.connecting, .ready, .nodeOff, .notInstalled, .zeusAsleep, .unreachable(lastReached: nil)] {
            XCTAssertFalse(s.opensConnectionSettings, "\(s)")
        }
    }

    func testSendReceiveGreyedWhenFipswcCantPay() {
        // Relay NWC: always on, whatever the FIPSWC status says.
        XCTAssertTrue(FipswcState.sendReceiveOn(fipswc: false, state: .revoked))
        // FIPSWC: on only while paysOn.
        XCTAssertTrue(FipswcState.sendReceiveOn(fipswc: true, state: .ready))
        XCTAssertTrue(FipswcState.sendReceiveOn(fipswc: true, state: .connecting))
        for s in [FipswcState.nodeOff, .notInstalled, .zeusAsleep, .unreachable(lastReached: nil), .revoked] {
            XCTAssertFalse(FipswcState.sendReceiveOn(fipswc: true, state: s), "\(s)")
        }
    }

    func testActionsAndRetries() {
        XCTAssertEqual(FipswcState.zeusAsleep.action, .openZeus)
        XCTAssertEqual(FipswcState.zeusAsleep.actionTitle, "Open Zeus")
        XCTAssertEqual(FipswcState.nodeOff.action, .openFipsNode)
        XCTAssertEqual(FipswcState.notInstalled.action, .installFipsNode)
        XCTAssertEqual(FipswcState.revoked.action, .pairAgain)
        // Back off 2-60 s when the far node is gone; retry on foreground when Zeus slept.
        XCTAssertTrue(FipswcState.unreachable(lastReached: nil).retriesOnTimer)
        XCTAssertTrue(FipswcState.zeusAsleep.retriesOnForeground)
        // Revoked stays off until paired again.
        XCTAssertFalse(FipswcState.revoked.retriesOnForeground)
        XCTAssertFalse(FipswcState.revoked.retriesOnTimer)
        XCTAssertEqual(FipsSignerStateLogic.backoff(attempt: 1), 2)
        XCTAssertEqual(FipsSignerStateLogic.backoff(attempt: 9), 60)
        XCTAssertEqual(FipswcState.answerWait, 8)
    }

    func testBridgeFailures() {
        XCTAssertEqual(FipswcState.state(for: .noReply, installed: true, lastReached: nil), .nodeOff)
        XCTAssertEqual(FipswcState.state(for: .noReply, installed: false, lastReached: nil), .notInstalled)
        XCTAssertEqual(FipswcState.state(for: .refused("unsupported"), installed: true, lastReached: nil), .nodeOff)
        XCTAssertEqual(FipswcState.state(for: .refused("no_service"), installed: true, lastReached: nil), .zeusAsleep)
        let last = Date(timeIntervalSince1970: 1)
        XCTAssertEqual(FipswcState.state(for: .refused("refused"), installed: true, lastReached: last), .unreachable(lastReached: last))
        XCTAssertEqual(FipswcState.state(for: .refused("not_connected"), installed: true, lastReached: nil), .unreachable(lastReached: nil))
        XCTAssertEqual(FipswcState.state(for: .badReply, installed: true, lastReached: nil), .unreachable(lastReached: nil))
    }

    /// The reach asks the bridge for a `stream` to Zeus's node and port only.
    func testReachAsksStreamToZeusNode() throws {
        let link = try XCTUnwrap(FipswcLink.parse("nostr+fipswc://\(W)?fips=npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d&fips_port=4900&secret=\(C)"))
        var asked: [String: Any] = [:]
        let tok = String(repeating: "a", count: 32), proof = String(repeating: "b", count: 32)
        let (state, grant) = FipswcState.reach(ask: { out in
            asked = try JSONSerialization.jsonObject(with: out) as! [String: Any]
            return Data(#"{"v":1,"op":"stream","ok":"stream","local":5555,"token":"\#(tok)","proof":"\#(proof)"}"#.utf8)
        }, link: link, installed: true, lastReached: nil)
        XCTAssertEqual(state, .ready)
        XCTAssertEqual(grant, FipsNodeBridge.StreamGrant(local: 5555, token: tok, proof: proof))
        XCTAssertEqual(asked["op"] as? String, "stream")
        XCTAssertEqual(asked["npub"] as? String, link.fipsNode)
        XCTAssertEqual(asked["port"] as? Int, 4900)

        let off = FipswcState.reach(ask: { _ in throw FipsNodeBridge.Failure.noReply }, link: link, installed: true, lastReached: nil)
        XCTAssertEqual(off.0, .nodeOff)
        XCTAssertNil(off.1)
    }

    // MARK: - Wire

    func testRequestIsNip44AndFilterHasP() {
        XCTAssertEqual(FipswcWire.requestTags(wallet: W), [["p", W], ["encryption", "nip44_v2"]])
        let f = FipswcWire.replyFilter(wallet: W, client: C)
        XCTAssertEqual(f["kinds"] as? [Int], [23195])
        XCTAssertEqual(f["authors"] as? [String], [W])
        XCTAssertEqual(f["#p"] as? [String], [C])
        XCTAssertNil(f["#e"])
    }

    func testClassify() {
        XCTAssertEqual(FipswcWire.classify(["EVENT", "s", ["kind": 23195]], requestId: ID, subId: "s"), .event)
        XCTAssertEqual(FipswcWire.classify(["OK", ID, true, ""], requestId: ID, subId: "s"), .accepted)
        XCTAssertEqual(FipswcWire.classify(["OK", ID, false, "restricted: unknown connection"], requestId: ID, subId: "s"),
                       .refused("restricted: unknown connection"))
        XCTAssertEqual(FipswcWire.classify(["OK", "other", false, "x"], requestId: ID, subId: "s"), .other)
        XCTAssertEqual(FipswcWire.classify(["CLOSED", "s", "restricted: this door serves one wallet"], requestId: ID, subId: "s"),
                       .refused("restricted: this door serves one wallet"))
        XCTAssertEqual(FipswcWire.classify(["CLOSED", "t", "x"], requestId: ID, subId: "s"), .other)
        XCTAssertEqual(FipswcWire.classify(["EOSE", "s"], requestId: ID, subId: "s"), .other)
        XCTAssertEqual(FipswcWire.classify(["NOTICE", "x"], requestId: ID, subId: "s"), .other)
    }

    func testRefusalStates() {
        XCTAssertEqual(FipswcWire.failure(forRefusal: "restricted: unknown connection").state, .revoked)
        XCTAssertEqual(FipswcWire.failure(forRefusal: "UNAUTHORIZED").state, .revoked)
        XCTAssertEqual(FipswcWire.failure(forRefusal: "restricted: nip44_v2 only").state, .zeusAsleep)
        XCTAssertNil(FipswcState.state(forDoorRefusal: "QUOTA_EXCEEDED"))
        XCTAssertEqual(FipswcFailure(state: .nodeOff).localizedDescription, "Turn on FIPS Node to reach Zeus")
    }
}
