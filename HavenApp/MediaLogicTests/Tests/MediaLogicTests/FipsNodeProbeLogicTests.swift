import XCTest
@testable import MediaLogic

final class FipsNodeProbeLogicTests: XCTestCase {
    private let npub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"
    private let addr = "fd13:2f39:a98c:31ba:addb:a652:5f5d:43f2"

    // MARK: status reply (fips-apple docs/BRIDGE_CONTRACT.md)

    func testStatusRequestNamesNostrVault() throws {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(FipsNodeProbeLogic.statusRequest.utf8)) as? [String: Any])
        XCTAssertEqual(o["v"] as? Int, 1)
        XCTAssertEqual(o["op"] as? String, "status")
        XCTAssertEqual(o["app"] as? String, FipsNodeProbeLogic.appName)
        XCTAssertEqual(FipsNodeProbeLogic.appName, "Nostr Vault")
    }

    func testRunningReplyGivesNpubAndAddress() {
        let reply = #"{"v":1,"op":"status","ok":"status","running":true,"npub":"\#(npub)","address":"\#(addr)","mtu":1280,"uptime_s":93,"peers_total":0,"peers":[]}"#
        XCTAssertEqual(FipsNodeProbeLogic.state(fromStatusReply: Data(reply.utf8)), .running(npub: npub, address: addr))
    }

    func testStoppedReplyIsInstalledIdle() {
        let reply = #"{"v":1,"op":"status","ok":"status","running":false}"#
        XCTAssertEqual(FipsNodeProbeLogic.state(fromStatusReply: Data(reply.utf8)), .installedIdle)
    }

    func testOtherRepliesAreNoAnswer() {
        for reply in [
            "not json",
            #"{"v":2,"op":"status","running":true,"address":"fd00::1"}"#,
            #"{"v":1,"op":"resolve","running":true,"address":"fd00::1"}"#,
            #"{"v":1,"op":"status","error":"invalid_input"}"#,
            #"{"v":1,"op":"status","running":true}"#,
            #"{"v":1,"op":"status","running":true,"address":"10.0.0.1"}"#,
        ] {
            XCTAssertNil(FipsNodeProbeLogic.state(fromStatusReply: Data(reply.utf8)), reply)
        }
    }

    func testRunningWithoutValidNpubKeepsAddress() {
        let reply = #"{"v":1,"op":"status","running":true,"npub":"nsec1oops","address":"\#(addr)"}"#
        XCTAssertEqual(FipsNodeProbeLogic.state(fromStatusReply: Data(reply.utf8)), .running(npub: nil, address: addr))
    }

    // MARK: Mac utun fallback

    func testFipsAddressExcludesTailscaleAndNonULA() {
        XCTAssertTrue(FipsNodeProbeLogic.isFipsAddress(addr))
        XCTAssertTrue(FipsNodeProbeLogic.isFipsAddress("fd62:cb13:cbed:7cd5:417:c36a:9156:d19e%utun5"))
        XCTAssertFalse(FipsNodeProbeLogic.isFipsAddress("fd7a:115c:a1e0:ab12:4843:cd96:6258:b240"))
        XCTAssertFalse(FipsNodeProbeLogic.isFipsAddress("fe80::1%utun3"))
        XCTAssertFalse(FipsNodeProbeLogic.isFipsAddress("2001:db8::1"))
        XCTAssertFalse(FipsNodeProbeLogic.isFipsAddress("garbage"))
    }

    func testUtunAddressPicksFipsTunnelOnly() {
        let ifs: [(name: String, address: String)] = [
            ("en0", "fd11:2233::1"),
            ("utun0", "fe80::abcd%utun0"),
            ("utun3", "fd7a:115c:a1e0::1"),
            ("utun5", "\(addr)%utun5"),
        ]
        XCTAssertEqual(FipsNodeProbeLogic.utunAddress(ifs), addr)
        XCTAssertNil(FipsNodeProbeLogic.utunAddress(Array(ifs.prefix(3))))
    }

    func testMacFallbackNeedsTheAppInstalled() {
        XCTAssertEqual(FipsNodeProbeLogic.macFallback(installed: false, utunAddress: addr), .absent)
        XCTAssertEqual(FipsNodeProbeLogic.macFallback(installed: true, utunAddress: nil), .installedIdle)
        XCTAssertEqual(FipsNodeProbeLogic.macFallback(installed: true, utunAddress: addr), .running(npub: nil, address: addr))
    }

    // MARK: status line

    func testStatusLine() {
        XCTAssertNil(FipsNodeProbeLogic.statusLine(.absent), "no install nudge")
        XCTAssertEqual(FipsNodeProbeLogic.statusLine(.installedIdle), "FIPS Node is installed but not running")
        XCTAssertEqual(FipsNodeProbeLogic.statusLine(.running(npub: npub, address: addr)), "Using FIPS Node · npub10xlxv…pkge6d")
        XCTAssertEqual(FipsNodeProbeLogic.statusLine(.running(npub: nil, address: addr)), "Using FIPS Node · \(addr)")
    }

    // MARK: two matching answers about 5 s apart

    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private var running: FipsNodeState { .running(npub: npub, address: addr) }

    func testOneAnswerNeverSwitches() {
        var g = FipsNodeSwitchGate()
        XCTAssertFalse(g.offer(running, at: t0))
        XCTAssertEqual(g.current, .absent)
    }

    func testTwoMatchingAnswersFiveSecondsApartSwitch() {
        var g = FipsNodeSwitchGate()
        XCTAssertFalse(g.offer(running, at: t0))
        XCTAssertTrue(g.offer(running, at: t0.addingTimeInterval(5)))
        XCTAssertEqual(g.current, running)
        XCTAssertNil(g.candidate)
    }

    func testMatchingAnswerTooSoonWaitsKeepingTheFirstTime() {
        var g = FipsNodeSwitchGate()
        _ = g.offer(running, at: t0)
        XCTAssertFalse(g.offer(running, at: t0.addingTimeInterval(1)))
        XCTAssertEqual(g.candidateAt, t0)
        XCTAssertTrue(g.offer(running, at: t0.addingTimeInterval(4.6)))
    }

    func testDifferentAnswerRestarts() {
        var g = FipsNodeSwitchGate()
        _ = g.offer(running, at: t0)
        XCTAssertFalse(g.offer(.installedIdle, at: t0.addingTimeInterval(5)))
        XCTAssertEqual(g.candidate, .installedIdle)
        XCTAssertFalse(g.offer(running, at: t0.addingTimeInterval(10)))
        XCTAssertEqual(g.current, .absent)
    }

    func testStaleFirstAnswerDoesNotConfirm() {
        var g = FipsNodeSwitchGate()
        _ = g.offer(running, at: t0)
        XCTAssertFalse(g.offer(running, at: t0.addingTimeInterval(60)))
        XCTAssertEqual(g.candidateAt, t0.addingTimeInterval(60))
        XCTAssertTrue(g.offer(running, at: t0.addingTimeInterval(65)))
    }

    func testAnswerMatchingCurrentClearsCandidate() {
        var g = FipsNodeSwitchGate()
        _ = g.offer(running, at: t0)
        XCTAssertFalse(g.offer(.absent, at: t0.addingTimeInterval(5)))
        XCTAssertNil(g.candidate)
    }

    func testNewNodeNpubCountsAsAChange() {
        var g = FipsNodeSwitchGate()
        _ = g.offer(running, at: t0)
        _ = g.offer(running, at: t0.addingTimeInterval(5))
        let reset = FipsNodeState.running(npub: "npub1other", address: "fd00::2")
        XCTAssertFalse(g.offer(reset, at: t0.addingTimeInterval(10)))
        XCTAssertTrue(g.offer(reset, at: t0.addingTimeInterval(15)))
        XCTAssertEqual(g.current, reset)
    }

    func testHandsBackToAbsentAfterTwoAnswers() {
        var g = FipsNodeSwitchGate()
        _ = g.offer(running, at: t0)
        _ = g.offer(running, at: t0.addingTimeInterval(5))
        XCTAssertFalse(g.offer(.absent, at: t0.addingTimeInterval(20)))
        XCTAssertEqual(g.current, running)
        XCTAssertTrue(g.offer(.absent, at: t0.addingTimeInterval(25)))
    }
}
