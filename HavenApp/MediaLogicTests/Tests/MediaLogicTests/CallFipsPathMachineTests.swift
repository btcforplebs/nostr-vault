import XCTest
@testable import MediaLogic

/// The FIPS path through the call machine: tags go on the offer/answer only
/// when the path can be taken, both sides agree on it, nothing WebRTC
/// gathered leaves on it, and its connect timeout says "No direct path."
final class CallFipsPathMachineTests: XCTestCase {
    let me = String(repeating: "a", count: 64)
    let bob = String(repeating: "b", count: 64)
    let now: Int64 = 1_800_000_000
    let callId = "550e8400-e29b-41d4-a716-446655440000"
    let mine = NIPACFipsTag(deviceNpub: "npub1mine", signature: String(repeating: "aa", count: 64))
    let theirs = NIPACFipsTag(deviceNpub: "npub1theirs", signature: String(repeating: "bb", count: 64))
    let srflx = NIPACIceCandidate(candidate: "candidate:1 1 udp 1 203.0.113.1 4 typ srflx raddr 10.0.0.2 rport 5", sdpMid: "0", sdpMLineIndex: 0)
    var n = 0

    func ev(_ kind: NIPACKind, fips: NIPACFipsTag? = nil, content: String = "sdp") -> NIPACEvent {
        n += 1
        var tags: [[String]] = [["p", me], ["call-id", callId]]
        if kind == .offer { tags.append(["call-type", "voice"]) }
        if let fips { tags.append(fips.tag) }
        return NIPACEvent(id: "e\(n)", pubkey: bob, createdAt: now, kind: kind.rawValue, tags: tags, content: content)!
    }
    let follows: (String) -> Bool = { _ in true }
    let verifyAll: (NIPACFipsTag, String, String) -> Bool = { _, _, _ in true }
    let verifyNone: (NIPACFipsTag, String, String) -> Bool = { _, _, _ in false }

    func sends(_ fx: [CallEffect]) -> [NIPACOutgoing] { fx.compactMap { if case .send(let o) = $0 { return o } else { return nil } } }

    func testCalleeTakesThePathAndTagsItsAnswer() {
        var m = CallStateMachine(ownPubkey: me)
        _ = m.receive(ev(.offer, fips: theirs), now: now, trusted: follows, verifyFips: verifyAll)
        _ = m.accept(ownFips: mine)
        XCTAssertEqual(m.session?.path, .fips(deviceNpub: "npub1theirs"))
        let answer = sends(m.localDescriptionReady("v=0"))[0]
        XCTAssertEqual(NIPACFipsTag(tags: answer.tags), mine)
    }

    func testCalleeWithAnUnverifiedProofStaysStunAndSendsNoTag() {
        var m = CallStateMachine(ownPubkey: me)
        _ = m.receive(ev(.offer, fips: theirs), now: now, trusted: follows, verifyFips: verifyNone)
        _ = m.accept(ownFips: mine)
        XCTAssertEqual(m.session?.path, .stunOnly)
        XCTAssertNil(NIPACFipsTag(tags: sends(m.localDescriptionReady("v=0"))[0].tags), "the device key isn't told to anyone off the path")
    }

    func testCallerTagsTheOfferAndTakesThePathOnlyOnATaggedAnswer() {
        var m = CallStateMachine(ownPubkey: me)
        _ = m.initiate(peer: bob, type: .voice, callId: callId, ownFips: mine)
        XCTAssertEqual(NIPACFipsTag(tags: sends(m.localDescriptionReady("v=0"))[0].tags), mine)
        _ = m.localCandidate(srflx)
        let fx = m.receive(ev(.answer, fips: theirs), now: now, trusted: follows, verifyFips: verifyAll)
        XCTAssertEqual(m.session?.path, .fips(deviceNpub: "npub1theirs"))
        XCTAssertTrue(sends(fx).isEmpty, "held candidates never leave on the FIPS path")
        XCTAssertTrue(sends(m.localCandidate(srflx)).isEmpty)

        var web = CallStateMachine(ownPubkey: me)
        _ = web.initiate(peer: bob, type: .voice, callId: callId, ownFips: mine)
        _ = web.localDescriptionReady("v=0")
        _ = web.localCandidate(srflx)
        let webFx = web.receive(ev(.answer), now: now, trusted: follows, verifyFips: verifyAll)
        XCTAssertEqual(web.session?.path, .stunOnly, "an untagged answer (web) is STUN-only")
        XCTAssertEqual(sends(webFx).map(\.kind), [.iceCandidate])
    }

    func testRemoteCandidatesIgnoredOnThePath() {
        var m = CallStateMachine(ownPubkey: me)
        _ = m.receive(ev(.offer, fips: theirs), now: now, trusted: follows, verifyFips: verifyAll)
        _ = m.accept(ownFips: mine)
        XCTAssertTrue(m.receive(ev(.iceCandidate, content: srflx.json), now: now, trusted: follows).isEmpty)
        XCTAssertTrue(m.remoteDescriptionApplied().isEmpty)
    }

    func testConnectTimeoutOnThePathSaysNoDirectPath() {
        var m = CallStateMachine(ownPubkey: me)
        _ = m.receive(ev(.offer, fips: theirs), now: now, trusted: follows, verifyFips: verifyAll)
        _ = m.accept(ownFips: mine)
        let fx = m.timerFired(.connect, callId: callId)
        XCTAssertEqual(m.phase, .ended(.connectFailed("No direct path.")))
        XCTAssertEqual(sends(fx).first?.content, "No direct path.")
    }
}
