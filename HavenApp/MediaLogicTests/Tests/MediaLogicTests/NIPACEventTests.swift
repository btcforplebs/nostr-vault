import XCTest
@testable import MediaLogic

/// NIP-AC (#2301) event structure E1-E18, ICE buffering B1-B12, the
/// candidate policy (no LAN, no TURN, no address in SDP) and the settings.
final class NIPACEventTests: XCTestCase {
    let me = String(repeating: "a", count: 64)
    let bob = String(repeating: "b", count: 64)
    let carol = String(repeating: "c", count: 64)
    let callId = "550e8400-e29b-41d4-a716-446655440000"

    func tag(_ tags: [[String]], _ name: String) -> [String]? { tags.first { $0.first == name } }

    // MARK: - E: building events

    func testE1_offerTags() {
        let o = NIPACOutgoing(kind: .offer, callId: callId, content: "sdp", recipients: [bob], wrapTo: [bob], callType: .video)
        XCTAssertEqual(o.tags, [["p", bob], ["call-id", callId], ["call-type", "video"], ["alt", "WebRTC call offer"]])
        XCTAssertEqual(o.kind.rawValue, 25050)
    }

    func testE2_to_E6_otherKindsHaveNoCallType() {
        for kind in [NIPACKind.answer, .iceCandidate, .hangup, .reject, .renegotiate] {
            let o = NIPACOutgoing(kind: kind, callId: callId, content: "", recipients: [bob], wrapTo: [bob], callType: .video)
            XCTAssertNil(tag(o.tags, "call-type"), "\(kind)")
            XCTAssertEqual(tag(o.tags, "call-id"), ["call-id", callId])
            XCTAssertEqual(tag(o.tags, "alt")?[1], kind.alt)
            XCTAssertEqual(tag(o.tags, "p"), ["p", bob])
        }
        XCTAssertEqual(NIPACKind.allCases.map(\.rawValue), [25050, 25051, 25052, 25053, 25054, 25055])
    }

    let sig128 = String(repeating: "ab", count: 64)

    func testFipsTagIsAppendedAndParsed() {
        let fips = NIPACFipsTag(deviceNpub: "npub1device", signature: sig128)
        let o = NIPACOutgoing(kind: .answer, callId: callId, content: "", recipients: [bob], wrapTo: [bob], extraTags: [fips.tag])
        XCTAssertEqual(NIPACFipsTag(tags: o.tags), fips)
        XCTAssertNil(NIPACFipsTag(tags: [["fips", "not-an-npub", sig128]]))
        XCTAssertNil(NIPACFipsTag(tags: [["fips", "npub1device", "short"]]), "a signature is 64 bytes")
    }

    /// The proof event's id matches nostr-tools' getEventHash for the same
    /// event, so web and Android sign and check the same bytes.
    func testFipsProofIdMatchesNostrTools() {
        let device = "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
        XCTAssertEqual(NIPACFipsTag.proofId(deviceHex: device, callId: callId, accountPubkey: bob.uppercased()),
                       "bcefd7ef3145e0a95f0e9138a2bfc90b52f62c29374b5f554d0d04987d7e9afc")
        let tag = NIPACFipsTag(deviceNpub: "npub1x", signature: "22cb14d82c062a148e42cbdee0869b1b5172365f19112f118451ebd7ba35936f16af4e32d864a3cdd9c67e3dc5c15e44e4da4f70c835666a6f8962c3d72525f8")
        let json = tag.proofEventJSON(deviceHex: device, callId: callId, accountPubkey: bob)!
        XCTAssertTrue(json.contains("\"created_at\":0") && json.contains("\"kind\":21242"))
        XCTAssertTrue(json.contains("bcefd7ef3145e0a95f0e9138a2bfc90b52f62c29374b5f554d0d04987d7e9afc"))
    }

    // MARK: - Parsing

    func testParseOffer() {
        let e = NIPACEvent(id: "1", pubkey: bob.uppercased(), createdAt: 5, kind: 25050,
                           tags: [["p", me], ["call-id", callId], ["call-type", "voice"], ["alt", "x"]], content: "sdp")
        XCTAssertEqual(e?.kind, .offer)
        XCTAssertEqual(e?.sender, bob, "pubkeys compare lowercased")
        XCTAssertEqual(e?.callType, .voice)
        XCTAssertEqual(e?.recipients, [me])
    }

    func testParseRejectsMalformed() {
        XCTAssertNil(NIPACEvent(id: "1", pubkey: bob, createdAt: 0, kind: 1, tags: [["p", me], ["call-id", callId]], content: ""))
        XCTAssertNil(NIPACEvent(id: "1", pubkey: bob, createdAt: 0, kind: 25053, tags: [["p", me]], content: ""), "no call-id")
        XCTAssertNil(NIPACEvent(id: "1", pubkey: bob, createdAt: 0, kind: 25053, tags: [["call-id", callId]], content: ""), "no p")
        XCTAssertNil(NIPACEvent(id: "1", pubkey: bob, createdAt: 0, kind: 25050, tags: [["p", me], ["call-id", callId]], content: ""), "offer without call-type")
        XCTAssertNil(NIPACEvent(id: "1", pubkey: bob, createdAt: 0, kind: 25050, tags: [["p", me], ["call-id", callId], ["call-type", "hologram"]], content: ""))
    }

    func testE7_E10_E16_groupDetection() {
        let single = NIPACEvent(id: "1", pubkey: bob, createdAt: 0, kind: 25050,
                                tags: [["p", me], ["call-id", callId], ["call-type", "voice"]], content: "")!
        XCTAssertFalse(single.isGroupCall)
        let group = NIPACEvent(id: "2", pubkey: bob, createdAt: 0, kind: 25050,
                               tags: [["p", me], ["p", carol], ["call-id", callId], ["call-type", "voice"]], content: "")!
        XCTAssertTrue(group.isGroupCall)
    }

    func testE17_E18_candidateJSONRoundTripsWithEscapes() {
        let c = NIPACIceCandidate(candidate: "candidate:1 1 udp 1 203.0.113.1 1 typ srflx \"q\" \\b", sdpMid: "0", sdpMLineIndex: 0)
        XCTAssertEqual(NIPACIceCandidate.parse(c.json), c)
        XCTAssertNil(NIPACIceCandidate.parse("{\"sdpMid\":\"0\"}"))
        // A null sdpMid (some browsers) still parses.
        XCTAssertEqual(NIPACIceCandidate.parse("{\"candidate\":\"x\",\"sdpMid\":null,\"sdpMLineIndex\":1}")?.sdpMLineIndex, 1)
    }

    // MARK: - Candidate policy

    func testOnlyPublicSrflxUDPLeaves_withRaddrBlanked() {
        func c(_ s: String) -> NIPACIceCandidate { NIPACIceCandidate(candidate: s, sdpMid: "0", sdpMLineIndex: 0) }
        let ok = CallCandidatePolicy.outgoing(c("candidate:1 1 udp 1677729535 203.0.113.1 44323 typ srflx raddr 10.0.0.5 rport 5000 generation 0"))
        XCTAssertEqual(ok?.candidate, "candidate:1 1 udp 1677729535 203.0.113.1 44323 typ srflx raddr 0.0.0.0 rport 0 generation 0")
        XCTAssertNotNil(CallCandidatePolicy.outgoing(c("a=candidate:1 1 UDP 1 2001:db8::5 4 typ srflx")))
        let refused = [
            "candidate:1 1 udp 2122260223 192.168.1.20 5000 typ host",
            "candidate:1 1 udp 2122260223 4b1c-mdns.local 5000 typ host",
            "candidate:1 1 udp 41885439 198.51.100.9 3478 typ relay raddr 203.0.113.1 rport 4",
            "candidate:1 1 tcp 1518280447 203.0.113.1 9 typ srflx tcptype active",
            "candidate:1 1 udp 1 10.1.2.3 5 typ srflx",
            "candidate:1 1 udp 1 172.20.0.1 5 typ srflx",
            "candidate:1 1 udp 1 100.100.1.1 5 typ srflx",
            "candidate:1 1 udp 1 169.254.1.1 5 typ srflx",
            "candidate:1 1 udp 1 127.0.0.1 5 typ srflx",
            "candidate:1 1 udp 1 fd00::1 5 typ srflx",
            "candidate:1 1 udp 1 fe80::1%en0 5 typ srflx",
            "candidate:1 1 udp 1 1.2.3.4 5 typ prflx",
            "garbage",
        ]
        for s in refused { XCTAssertNil(CallCandidatePolicy.outgoing(c(s)), s) }
        XCTAssertFalse(CallCandidatePolicy.incomingAllowed(c(refused[0])))
        XCTAssertFalse(CallCandidatePolicy.incomingAllowed(c(refused[2])), "never a TURN path")
    }

    func testScrubSDPRemovesEveryAddressKeepsTheRest() {
        let sdp = [
            "v=0", "o=- 4611731400430051336 2 IN IP4 192.168.1.20", "s=-", "t=0 0",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111", "c=IN IP4 203.0.113.1", "a=rtcp:9 IN IP4 203.0.113.1",
            "a=candidate:1 1 udp 2122260223 192.168.1.20 5000 typ host", "a=end-of-candidates",
            "a=ice-ufrag:abcd", "a=ice-pwd:secret", "a=fingerprint:sha-256 AA:BB", "a=rtpmap:111 opus/48000/2", "",
        ].joined(separator: "\r\n")
        let clean = CallCandidatePolicy.scrubSDP(sdp)
        XCTAssertFalse(clean.contains("192.168"))
        XCTAssertFalse(clean.contains("203.0.113"))
        XCTAssertFalse(clean.contains("a=candidate"))
        XCTAssertTrue(clean.contains("c=IN IP4 0.0.0.0\r\n"))
        XCTAssertTrue(clean.contains("o=- 4611731400430051336 2 IN IP4 127.0.0.1\r\n"))
        for kept in ["a=ice-ufrag:abcd", "a=ice-pwd:secret", "a=fingerprint:sha-256 AA:BB", "a=rtpmap:111 opus/48000/2", "m=audio 9"] {
            XCTAssertTrue(clean.contains(kept), kept)
        }
        XCTAssertTrue(CallCandidatePolicy.sdpRevealsAddress(sdp))
        XCTAssertFalse(CallCandidatePolicy.sdpRevealsAddress(clean), "scrubbing twice changes nothing")
    }

    // MARK: - B: ICE buffering

    let c1 = NIPACIceCandidate(candidate: "candidate:1 1 udp 1 203.0.113.1 1 typ srflx", sdpMid: "0", sdpMLineIndex: 0)
    let c2 = NIPACIceCandidate(candidate: "candidate:2 1 udp 1 203.0.113.2 2 typ srflx", sdpMid: "0", sdpMLineIndex: 0)
    let c3 = NIPACIceCandidate(candidate: "candidate:3 1 udp 1 203.0.113.3 3 typ srflx", sdpMid: "0", sdpMLineIndex: 0)

    func testB1_B2_B9_globalBufferPerPeer() {
        var b = CallIceBuffer()
        XCTAssertTrue(b.receive(c1, from: bob).isEmpty)
        XCTAssertTrue(b.receive(c2, from: bob).isEmpty)
        XCTAssertTrue(b.receive(c3, from: carol).isEmpty)
        XCTAssertEqual(b.global[bob], [c1, c2])
        XCTAssertEqual(b.global[carol], [c3])
    }

    func testB3_B4_B7_B10_drainOnSessionThenFlushOnRemoteDescription() {
        var b = CallIceBuffer()
        _ = b.receive(c1, from: bob)
        _ = b.receive(c3, from: carol)
        b.openSession(peer: bob)
        XCTAssertNil(b.global[bob])
        XCTAssertEqual(b.global[carol], [c3], "the other peer's buffer stays")
        XCTAssertEqual(b.session, [c1], "kept until the remote description")
        XCTAssertEqual(b.remoteDescriptionApplied(), [c1])
        XCTAssertTrue(b.session.isEmpty)
    }

    func testB5_B6_afterSessionBeforeAndAfterRemoteDescription() {
        var b = CallIceBuffer()
        b.openSession(peer: bob)
        XCTAssertTrue(b.receive(c1, from: bob).isEmpty)
        XCTAssertEqual(b.remoteDescriptionApplied(), [c1])
        XCTAssertEqual(b.receive(c2, from: bob), [c2])
    }

    func testB11_fullFlow_ringingAcceptPreDescFlushPostDesc() {
        var b = CallIceBuffer()
        _ = b.receive(c1, from: bob)          // ringing
        b.openSession(peer: bob)              // accept
        _ = b.receive(c2, from: bob)          // before remote description
        XCTAssertEqual(b.remoteDescriptionApplied(), [c1, c2])
        XCTAssertEqual(b.receive(c3, from: bob), [c3])
    }

    func testBufferDropsDisallowedAndCaps() {
        var b = CallIceBuffer()
        let host = NIPACIceCandidate(candidate: "candidate:1 1 udp 1 192.168.0.2 1 typ host", sdpMid: "0", sdpMLineIndex: 0)
        _ = b.receive(host, from: bob)
        XCTAssertNil(b.global[bob])
        for _ in 0..<100 { _ = b.receive(c1, from: bob) }
        XCTAssertEqual(b.global[bob]?.count, CallIceBuffer.perPeerCap)
        for i in 0..<20 { _ = b.receive(c1, from: String(repeating: String(i % 10), count: 63) + "f") }
        XCTAssertLessThanOrEqual(b.global.count, CallIceBuffer.peerCap)
    }

    // MARK: - Settings

    func testSettingsDefaultsAndClamp() {
        let d = UserDefaults(suiteName: "CallSettingsTests-\(UUID().uuidString)")!
        XCTAssertEqual(CallSettings.ringSeconds(d), 60)
        XCTAssertEqual(CallSettings.staleSeconds(d), 20)
        CallSettings.setRingSeconds(30, d)
        CallSettings.setStaleSeconds(500, d)
        XCTAssertEqual(CallSettings.ringSeconds(d), 30)
        XCTAssertEqual(CallSettings.staleSeconds(d), CallSettings.staleRange.upperBound)
        XCTAssertEqual(CallSettings.machineSettings(d).ringSeconds, 30)
    }
}
