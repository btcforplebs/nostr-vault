import XCTest
@testable import MediaLogic

/// NIP-AC (#2301) state machine table S1-S29 and R1-R7, plus Logen's call
/// rules (go 26ee9eed): follow-gated ringing, no candidate before Accept,
/// a failed connect ends with a reason, and every end releases exactly once.
final class CallStateMachineTests: XCTestCase {
    let me = String(repeating: "a", count: 64)
    let bob = String(repeating: "b", count: 64)
    let carol = String(repeating: "c", count: 64)
    let now: Int64 = 1_800_000_000
    let callId = "550e8400-e29b-41d4-a716-446655440000"
    let srflx = NIPACIceCandidate(candidate: "candidate:1 1 udp 1677729535 203.0.113.1 44323 typ srflx raddr 192.168.1.20 rport 50000 generation 0",
                                  sdpMid: "0", sdpMLineIndex: 0)
    var nextId = 0

    func machine() -> CallStateMachine { CallStateMachine(ownPubkey: me) }

    func event(_ kind: NIPACKind, from sender: String? = nil, to: [String]? = nil, callId: String? = nil,
               content: String = "", type: CallMediaType? = .voice, age: Int64 = 0, id: String? = nil) -> NIPACEvent {
        nextId += 1
        var tags = (to ?? [me]).map { ["p", $0] }
        tags.append(["call-id", callId ?? self.callId])
        if kind == .offer, let type { tags.append(["call-type", type.rawValue]) }
        tags.append(["alt", kind.alt])
        return NIPACEvent(id: id ?? "ev\(nextId)", pubkey: sender ?? bob, createdAt: now - age,
                          kind: kind.rawValue, tags: tags, content: content)!
    }

    func follows(_ pubkey: String) -> Bool { pubkey == bob || pubkey == carol }
    func nobody(_ pubkey: String) -> Bool { false }

    func sends(_ effects: [CallEffect]) -> [NIPACOutgoing] {
        effects.compactMap { if case .send(let o) = $0 { return o } else { return nil } }
    }

    func releases(_ effects: [CallEffect]) -> Int {
        effects.filter { if case .release = $0 { return true } else { return false } }.count
    }

    /// A ringing machine for an offer from Bob.
    func ringing(type: CallMediaType = .voice) -> CallStateMachine {
        var m = machine()
        _ = m.receive(event(.offer, content: "v=0\r\n", type: type), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .incoming)
        return m
    }

    /// A machine in a call with Bob that we placed, answered.
    func calling() -> CallStateMachine {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        _ = m.localDescriptionReady("v=0\r\n")
        _ = m.receive(event(.answer, content: "v=0\r\nanswer"), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .connecting)
        return m
    }

    // MARK: - S table

    func testS1_S22_freshOfferFromFollowRings() {
        var m = machine()
        let fx = m.receive(event(.offer, content: "sdp"), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .incoming)
        XCTAssertTrue(fx.contains(.ring(m.session!)))
        XCTAssertTrue(fx.contains(.schedule(.ring, callId: callId, seconds: 60)))
        XCTAssertEqual(m.session?.remoteOffer, "sdp")
        XCTAssertFalse(m.session!.isCaller)
    }

    func testS2_strangerIsIgnoredSilently() {
        var m = machine()
        let fx = m.receive(event(.offer), now: now, trusted: nobody)
        XCTAssertEqual(m.phase, .idle)
        XCTAssertTrue(fx.isEmpty, "nothing is sent to a stranger, not even a reject")
    }

    func testS3_acceptGoesConnectingAndStartsMedia() {
        var m = ringing()
        let fx = m.accept()
        XCTAssertEqual(m.phase, .connecting)
        XCTAssertTrue(fx.contains(.stopRinging))
        XCTAssertTrue(fx.contains(.startMedia(m.session!)))
        XCTAssertTrue(fx.contains(.schedule(.connect, callId: callId, seconds: 20)))
    }

    func testS4_peerConnected() {
        var m = ringing()
        _ = m.accept()
        _ = m.mediaConnected()
        XCTAssertEqual(m.phase, .connected)
    }

    func testS5_peerHangsUp() {
        var m = calling()
        _ = m.mediaConnected()
        let fx = m.receive(event(.hangup), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .ended(.peerHangup))
        XCTAssertEqual(releases(fx), 1)
    }

    func testS6_endedResetsToIdleAfterTimer() {
        var m = calling()
        let fx = m.hangup()
        XCTAssertTrue(fx.contains(.schedule(.idle, callId: callId, seconds: 2)))
        _ = m.timerFired(.idle, callId: callId)
        XCTAssertEqual(m.phase, .idle)
        XCTAssertNil(m.session)
    }

    func testS7_initiate() {
        var m = machine()
        let fx = m.initiate(peer: bob, type: .video, callId: callId)
        XCTAssertEqual(m.phase, .offering)
        XCTAssertTrue(fx.contains(.startMedia(m.session!)))
        XCTAssertTrue(fx.contains(.schedule(.ring, callId: callId, seconds: 60)))
        let offer = sends(m.localDescriptionReady("v=0\r\n"))
        XCTAssertEqual(offer.count, 1)
        XCTAssertEqual(offer[0].kind, .offer)
        XCTAssertEqual(offer[0].callType, .video)
        XCTAssertEqual(offer[0].wrapTo, [bob])
        XCTAssertTrue(sends(m.localDescriptionReady("again")).isEmpty, "one offer per call")
    }

    func testS8_answerReceived() {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        _ = m.localDescriptionReady("v=0")
        let fx = m.receive(event(.answer, content: "ans"), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .connecting)
        XCTAssertTrue(fx.contains(.applyAnswer("ans")))
    }

    func testS9_rejectIncoming_alsoTellsYourOtherDevices() {
        var m = ringing()
        let fx = m.reject()
        XCTAssertEqual(m.phase, .ended(.rejected))
        let out = sends(fx)
        XCTAssertEqual(out.map(\.kind), [.reject])
        XCTAssertEqual(out[0].wrapTo, [bob, me], "signed once, wrapped to Bob and to your other devices")
        XCTAssertEqual(out[0].recipients, [bob])
        XCTAssertEqual(releases(fx), 1)
    }

    func testS10_peerRejects_andBusy() {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        _ = m.receive(event(.reject), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .ended(.peerRejected))

        var b = machine()
        _ = b.initiate(peer: bob, type: .voice, callId: callId)
        _ = b.receive(event(.reject, content: "busy"), now: now, trusted: follows)
        XCTAssertEqual(b.phase, .ended(.busy))
    }

    func testS11_busyAutoReject() {
        var m = calling()
        _ = m.mediaConnected()
        let fx = m.receive(event(.offer, from: carol, callId: "other"), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .connected)
        let out = sends(fx)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].kind, .reject)
        XCTAssertEqual(out[0].content, "busy")
        XCTAssertEqual(out[0].callId, "other")
        XCTAssertEqual(out[0].wrapTo, [carol])
    }

    func testBusyIsNotSentToAStranger() {
        var m = calling()
        let stranger = String(repeating: "d", count: 64)
        XCTAssertTrue(m.receive(event(.offer, from: stranger, callId: "x"), now: now, trusted: follows).isEmpty)
    }

    func testS12_staleEventsChangeNothing() {
        var m = machine()
        XCTAssertTrue(m.receive(event(.offer, age: 21), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .idle)
        // Far in the future is no better.
        XCTAssertTrue(m.receive(event(.offer, age: -60), now: now, trusted: follows).isEmpty)
        // The stale setting moves the line.
        m.settings.staleSeconds = 45
        _ = m.receive(event(.offer, age: 30), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .incoming)
    }

    func testS13_duplicateEventActsOnce() {
        var m = calling()
        _ = m.mediaConnected()
        _ = m.hangup()
        _ = m.timerFired(.idle, callId: callId)
        let offer = event(.offer, callId: "new", id: "dup")
        _ = m.receive(offer, now: now, trusted: follows)
        _ = m.reject()
        _ = m.timerFired(.idle, callId: "new")
        XCTAssertTrue(m.receive(offer, now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .idle)
    }

    func testS14_S15_selfCandidateAndHangupEchoesIgnored() {
        var m = calling()
        _ = m.mediaConnected()
        XCTAssertTrue(m.receive(event(.iceCandidate, from: me, to: [bob], content: srflx.json), now: now, trusted: follows).isEmpty)
        XCTAssertTrue(m.receive(event(.hangup, from: me, to: [bob]), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .connected)
    }

    func testS16_selfAnswerWhileRinging_answeredElsewhere() {
        var m = ringing()
        let fx = m.receive(event(.answer, from: me, to: [me]), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .ended(.answeredElsewhere))
        XCTAssertTrue(fx.contains(.stopRinging))
        XCTAssertEqual(releases(fx), 1)
        XCTAssertTrue(sends(fx).isEmpty)
    }

    func testSelfRejectWhileRinging_rejectedElsewhere_matchingCallOnly() {
        var m = ringing()
        XCTAssertTrue(m.receive(event(.reject, from: me, to: [me], callId: "other"), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .incoming)
        _ = m.receive(event(.reject, from: me, to: [me]), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .ended(.rejectedElsewhere))
    }

    func testSelfAnswerSignedOnceWithPeerInP_answeredElsewhere() {
        // Web (and this app) sign the answer once with the caller in `p` and
        // wrap the same event to themselves.
        var m = ringing()
        _ = m.receive(event(.answer, from: me, to: [bob]), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .ended(.answeredElsewhere))
    }

    func testResentOfferForAnEndedCallNeverRingsAgain() {
        var m = ringing()
        _ = m.reject()
        _ = m.timerFired(.idle, callId: callId)
        XCTAssertTrue(m.receive(event(.offer), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .idle)
    }

    func testS17_selfAnswerWhileOfferingIgnored() {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        XCTAssertTrue(m.receive(event(.answer, from: me, to: [me]), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .offering)
    }

    func testS18_S19_S20_hangupFromEachStateSendsHangupAndReleasesOnce() {
        var offering = machine()
        _ = offering.initiate(peer: bob, type: .voice, callId: callId)
        let connecting = calling()
        var connected = calling()
        _ = connected.mediaConnected()
        for var m in [offering, connecting, connected] {
            let fx = m.hangup()
            XCTAssertEqual(m.phase, .ended(.hangup))
            XCTAssertEqual(sends(fx).map(\.kind), [.hangup])
            XCTAssertEqual(releases(fx), 1)
            XCTAssertTrue(m.hangup().isEmpty, "a second hangup does nothing")
        }
    }

    func testS21_hangupFromIdleIsNoop() {
        var m = machine()
        XCTAssertTrue(m.hangup().isEmpty)
        XCTAssertEqual(m.phase, .idle)
    }

    func testS23_S24_wrongCallIdIgnored() {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        XCTAssertTrue(m.receive(event(.answer, callId: "wrong"), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .offering)

        var c = calling()
        _ = c.mediaConnected()
        XCTAssertTrue(c.receive(event(.hangup, callId: "wrong"), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(c.phase, .connected)
    }

    func testAnswerFromSomeoneElseIgnored() {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        XCTAssertTrue(m.receive(event(.answer, from: carol), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .offering)
    }

    func testS25_candidatesForwardedOnceRemoteDescriptionIsSet() {
        var m = calling()
        XCTAssertTrue(m.receive(event(.iceCandidate, content: srflx.json), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.remoteDescriptionApplied(), [.addRemoteCandidates([srflx])])
        let later = NIPACIceCandidate(candidate: "candidate:2 1 udp 1 198.51.100.7 5000 typ srflx", sdpMid: "0", sdpMLineIndex: 0)
        XCTAssertEqual(m.receive(event(.iceCandidate, content: later.json), now: now, trusted: follows),
                       [.addRemoteCandidates([later])])
    }

    func testS27_resetReturnsToIdleAndReleasesAnActiveCall() {
        var m = calling()
        let fx = m.reset()
        XCTAssertEqual(m.phase, .idle)
        XCTAssertEqual(releases(fx), 1)
        var idle = machine()
        XCTAssertTrue(idle.reset().isEmpty)
    }

    func testS28_videoTypeCarriedThrough() {
        var m = ringing(type: .video)
        _ = m.accept()
        _ = m.mediaConnected()
        XCTAssertEqual(m.session?.type, .video)
    }

    func testS29_callerCancelsWhileRinging() {
        var m = ringing()
        let fx = m.receive(event(.hangup), now: now, trusted: follows)
        XCTAssertEqual(m.phase, .ended(.peerHangup))
        XCTAssertTrue(fx.contains(.stopRinging))
    }

    // MARK: - Timers (ring setting, connect failure)

    func testRingTimeoutCaller_sendsHangup_noAnswer() {
        var m = machine()
        m.settings.ringSeconds = 30
        let start = m.initiate(peer: bob, type: .voice, callId: callId)
        XCTAssertTrue(start.contains(.schedule(.ring, callId: callId, seconds: 30)))
        let fx = m.timerFired(.ring, callId: callId)
        XCTAssertEqual(m.phase, .ended(.noAnswer))
        XCTAssertEqual(sends(fx).map(\.kind), [.hangup])
        XCTAssertEqual(releases(fx), 1)
    }

    func testRingTimeoutCallee_missed_sendsNothing() {
        var m = ringing()
        let fx = m.timerFired(.ring, callId: callId)
        XCTAssertEqual(m.phase, .ended(.missed))
        XCTAssertTrue(sends(fx).isEmpty)
        XCTAssertTrue(fx.contains(.stopRinging))
    }

    func testTimerForAnOldCallIgnored() {
        var m = ringing()
        XCTAssertTrue(m.timerFired(.ring, callId: "old").isEmpty)
        XCTAssertEqual(m.phase, .incoming)
    }

    func testConnectTimeoutEndsWithAReason() {
        var m = calling()
        let fx = m.timerFired(.connect, callId: callId)
        XCTAssertEqual(m.phase, .ended(.connectFailed(CallStateMachine.connectFailedReason)))
        XCTAssertEqual(sends(fx).first?.content, CallStateMachine.connectFailedReason)
        XCTAssertEqual(releases(fx), 1)
        // Already connected: the connect timer is spent.
        var c = calling()
        _ = c.mediaConnected()
        XCTAssertTrue(c.timerFired(.connect, callId: callId).isEmpty)
    }

    func testMediaFailedEndsWithItsReason() {
        var m = calling()
        _ = m.mediaConnected()
        _ = m.mediaFailed("Connection lost")
        XCTAssertEqual(m.phase, .ended(.connectFailed("Connection lost")))
    }

    // MARK: - No candidate before Accept

    func testCallerHoldsCandidatesUntilTheAnswer() {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        _ = m.localDescriptionReady("v=0")
        XCTAssertTrue(m.localCandidate(srflx).isEmpty, "nothing leaves while the callee has not accepted")
        let fx = m.receive(event(.answer, content: "a"), now: now, trusted: follows)
        let out = sends(fx)
        XCTAssertEqual(out.map(\.kind), [.iceCandidate])
        XCTAssertFalse(out[0].content.contains("192.168"), "the LAN address in raddr is blanked")
        XCTAssertEqual(sends(m.localCandidate(srflx)).count, 1, "after the answer, candidates trickle")
    }

    func testCalleeSendsNothingBeforeAcceptAndCandidatesOnlyAfterItsAnswer() {
        var m = ringing()
        XCTAssertTrue(m.localCandidate(srflx).isEmpty)
        _ = m.accept()
        XCTAssertTrue(m.localCandidate(srflx).isEmpty, "held until the answer is out")
        let out = sends(m.localDescriptionReady("v=0\r\nc=IN IP4 192.168.1.20\r\na=candidate:1 1 udp 1 192.168.1.20 5 typ host\r\n"))
        // Both held candidates (one from while ringing) go out after the answer.
        XCTAssertEqual(out.map(\.kind), [.answer, .iceCandidate, .iceCandidate])
        XCTAssertFalse(out[0].content.contains("192.168"))
        XCTAssertFalse(out[0].content.contains("a=candidate"))
        XCTAssertEqual(out[0].wrapTo, [bob, me], "your other devices hear it was answered")
    }

    func testHostAndRelayCandidatesNeverLeave() {
        var m = calling()
        let host = NIPACIceCandidate(candidate: "candidate:1 1 udp 2122260223 192.168.1.20 5000 typ host", sdpMid: "0", sdpMLineIndex: 0)
        let relay = NIPACIceCandidate(candidate: "candidate:3 1 udp 41885439 198.51.100.9 3478 typ relay raddr 203.0.113.1 rport 4", sdpMid: "0", sdpMLineIndex: 0)
        XCTAssertTrue(m.localCandidate(host).isEmpty)
        XCTAssertTrue(m.localCandidate(relay).isEmpty)
    }

    func testOfferSDPCarriesNoAddress() {
        var m = machine()
        _ = m.initiate(peer: bob, type: .voice, callId: callId)
        let sdp = "v=0\r\no=- 1 2 IN IP4 192.168.1.20\r\nc=IN IP4 203.0.113.1\r\na=candidate:1 1 udp 1 203.0.113.1 5 typ srflx\r\na=ice-ufrag:abc\r\n"
        let offer = sends(m.localDescriptionReady(sdp))[0]
        XCTAssertFalse(offer.content.contains("203.0.113.1"))
        XCTAssertFalse(offer.content.contains("192.168"))
        XCTAssertTrue(offer.content.contains("a=ice-ufrag:abc"))
    }

    // MARK: - ICE buffering through ringing (B8, B11)

    func testCandidatesFromRingingCallerSurviveAccept() {
        var m = machine()
        // A candidate before the offer (relays race), then the offer.
        _ = m.receive(event(.iceCandidate, content: srflx.json), now: now, trusted: follows)
        _ = m.receive(event(.offer, content: "o"), now: now, trusted: follows)
        _ = m.accept()
        XCTAssertEqual(m.remoteDescriptionApplied(), [.addRemoteCandidates([srflx])])
    }

    func testStrangersCandidatesAreNotHeld() {
        var m = machine()
        let stranger = String(repeating: "d", count: 64)
        _ = m.receive(event(.iceCandidate, from: stranger, content: srflx.json), now: now, trusted: follows)
        XCTAssertTrue(m.remoteCandidates.global.isEmpty)
    }

    // MARK: - Renegotiation R1-R7

    func testR1_R2_renegotiateForwardedInConnectingAndConnected() {
        var m = calling()
        XCTAssertEqual(m.receive(event(.renegotiate, content: "r1"), now: now, trusted: follows), [.remoteRenegotiate("r1")])
        _ = m.mediaConnected()
        XCTAssertEqual(m.receive(event(.renegotiate, content: "r2"), now: now, trusted: follows), [.remoteRenegotiate("r2")])
    }

    func testR3_R4_renegotiateIgnoredWhenIdleOrWrongCall() {
        var m = machine()
        XCTAssertTrue(m.receive(event(.renegotiate), now: now, trusted: follows).isEmpty)
        var c = calling()
        XCTAssertTrue(c.receive(event(.renegotiate, callId: "wrong"), now: now, trusted: follows).isEmpty)
    }

    func testR5_R7_renegotiationIsAnsweredWithAnAnswerSameCallId() {
        var m = calling()
        _ = m.mediaConnected()
        _ = m.receive(event(.renegotiate, content: "r"), now: now, trusted: follows)
        let out = sends(m.localDescriptionReady("v=0"))
        XCTAssertEqual(out.map(\.kind), [.answer])
        XCTAssertEqual(out[0].callId, callId)
        XCTAssertEqual(out[0].wrapTo, [bob])
    }

    func testOwnRenegotiationAnswerApplied_strayAnswerIgnored() {
        var m = calling()
        _ = m.mediaConnected()
        XCTAssertTrue(m.receive(event(.answer, content: "stray"), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(sends(m.localRenegotiationReady("v=0")).map(\.kind), [.renegotiate])
        XCTAssertEqual(m.receive(event(.answer, content: "ok"), now: now, trusted: follows), [.applyAnswer("ok")])
    }

    func testR6_glareHigherPubkeyWins() {
        XCTAssertTrue(CallStateMachine.winsGlare(own: bob, peer: me))
        XCTAssertFalse(CallStateMachine.winsGlare(own: me, peer: bob))
    }

    // MARK: - Group offers are not supported in v1

    func testGroupOfferIgnored() {
        var m = machine()
        XCTAssertTrue(m.receive(event(.offer, to: [me, carol]), now: now, trusted: follows).isEmpty)
        XCTAssertEqual(m.phase, .idle)
    }

    func testOfferNotAddressedToYouIgnored() {
        var m = machine()
        XCTAssertTrue(m.receive(event(.offer, to: [carol]), now: now, trusted: follows).isEmpty)
    }

    // MARK: - Every end releases exactly once

    func testEveryEndingReleasesOnce() {
        let hangupEvent = event(.hangup)
        let selfAnswer = event(.answer, from: me, to: [me])
        let id = callId, t = now
        let trust: (String) -> Bool = { [bob, carol] in $0 == bob || $0 == carol }
        var endings: [(String, CallStateMachine, (inout CallStateMachine) -> [CallEffect])] = []
        endings.append(("reject", ringing(), { $0.reject() }))
        endings.append(("missed", ringing(), { $0.timerFired(.ring, callId: id) }))
        endings.append(("caller cancel", ringing(), { $0.receive(hangupEvent, now: t, trusted: trust) }))
        endings.append(("answered elsewhere", ringing(), { $0.receive(selfAnswer, now: t, trusted: trust) }))
        endings.append(("hangup connecting", calling(), { $0.hangup() }))
        endings.append(("peer hangup", calling(), { $0.receive(hangupEvent, now: t, trusted: trust) }))
        endings.append(("connect timeout", calling(), { $0.timerFired(.connect, callId: id) }))
        endings.append(("media failed", calling(), { $0.mediaFailed("x") }))
        endings.append(("reset", calling(), { $0.reset() }))
        for (name, start, finish) in endings {
            var m = start
            let fx = finish(&m)
            XCTAssertEqual(releases(fx), 1, name)
            let again = m.hangup() + m.reset() + m.mediaFailed("again")
            XCTAssertEqual(releases(again), 0, "\(name): released twice")
        }
    }
}
