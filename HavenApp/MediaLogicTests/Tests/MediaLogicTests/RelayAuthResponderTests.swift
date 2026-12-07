import XCTest
@testable import MediaLogic

/// NIP-42 on the feed and post sockets (A-O9): own relays only, one AUTH per
/// connection, the refused REQ / EVENT sent again after the OK, no false
/// "Sign-in refused", and a socket signs only as the account it was dialled for.
final class RelayAuthResponderTests: XCTestCase {
    private let own = "wss://paid.example"
    private let lookup = "wss://purplepag.es"
    private let me = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)

    private func req(_ id: String) -> String { "[\"REQ\",\"\(id)\",{\"kinds\":[1]}]" }
    private func event(_ id: String) -> String { "[\"EVENT\",{\"id\":\"\(id)\",\"kind\":1,\"content\":\"hi\"}]" }
    private func frame(_ text: String) -> (String, [Any]) {
        let json = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [Any]
        return (json[0] as! String, json)
    }
    private func receive(_ s: inout RelayAuthState, _ text: String, auto: Bool = true) -> RelayAuthState.Step {
        let (type, json) = frame(text)
        return s.receive(type: type, json: json, auto: { auto })
    }

    // MARK: - State

    func testRefusedREQIsSentAgainAfterOK() {
        var s = RelayAuthState()
        s.sent(req("feed-1"))
        // Own relay: the challenge is answered at once (as Android's D-O9).
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch1\"]"), .sign(challenge: "ch1"))
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"feed-1\",\"auth-required: pay\"]"), .none) // waits for the sign-in
        XCTAssertTrue(s.hasSigned)
        s.authSent(id: "auth-1")
        XCTAssertFalse(s.isAccepted)
        XCTAssertEqual(receive(&s, "[\"OK\",\"auth-1\",true,\"\"]"), .resend([req("feed-1")]))
        XCTAssertTrue(s.isAccepted) // GroupSocket asks its REQs again now
    }

    func testChallengeAfterRefusalStillSigns() {
        var s = RelayAuthState()
        s.sent(req("feed-1"))
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"feed-1\",\"auth-required: who\"]"), .none)
        XCTAssertTrue(s.awaitsRetry("feed-1", auto: { true }))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
    }

    func testRefusedPostIsSentAgain() {
        var s = RelayAuthState()
        let post = event("e1")
        s.sent(post)
        XCTAssertEqual(receive(&s, "[\"OK\",\"e1\",false,\"auth-required: sign in\"]"), .none)
        XCTAssertTrue(s.awaitsRetry("e1", auto: { true }), "the challenge is on its way")
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertTrue(s.awaitsRetry("e1", auto: { true }))
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([post]))
    }

    /// The AUTH's OK resends the post; until the post's own OK, the caller's
    /// timeout keeps waiting (it used to see "not waiting" right after the
    /// AUTH's OK and could time the resent post out).
    func testResentPostAwaitsItsOwnOK() {
        var s = RelayAuthState()
        s.sent(event("e1"))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertEqual(receive(&s, "[\"OK\",\"e1\",false,\"auth-required: sign in\"]"), .none)
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([event("e1")]))
        XCTAssertTrue(s.awaitsRetry("e1", auto: { false }), "resent: its OK is on its way")
        XCTAssertEqual(receive(&s, "[\"OK\",\"e1\",true,\"\"]"), .none)
        XCTAssertFalse(s.awaitsRetry("e1", auto: { false }), "answered: the caller reports it")
    }

    /// A resent REQ is not held: readers only ask on CLOSED, and its EOSE is not read here.
    func testResentREQIsNotHeld() {
        var s = RelayAuthState()
        s.sent(req("r1"))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"r1\",\"auth-required: x\"]"), .none)
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([req("r1")]))
        XCTAssertFalse(s.awaitsRetry("r1", auto: { true }))
    }

    // MARK: - The caller reads frames after this state (Tron #3210 items 1, 3, 4)

    /// The AUTH's OK is in before the reader reaches the refusal CLOSED: the
    /// CLOSED is still not the answer, and a second refusal (of the resend) is.
    func testREQRefusalReadAfterAuthOKIsHeldOnce() {
        var s = RelayAuthState()
        s.sent(req("r1"))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"r1\",\"auth-required: x\"]"), .none)
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([req("r1")]))
        XCTAssertTrue(s.takeRefusal("r1", auto: { true }), "the resent REQ answers")
        XCTAssertFalse(s.takeRefusal("r1", auto: { true }), "taken once: a later CLOSED ends the read")
    }

    /// The reader read the CLOSED while signing: that took the refusal, so the
    /// resend's own refusal is the answer.
    func testREQRefusalReadWhileSigningIsNotTakenTwice() {
        var s = RelayAuthState()
        s.sent(req("r1"))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"r1\",\"auth-required: x\"]"), .none)
        XCTAssertTrue(s.takeRefusal("r1", auto: { true }))
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([req("r1")]))
        XCTAssertFalse(s.takeRefusal("r1", auto: { true }))
    }

    /// Both the AUTH's OK and the resent post's OK are in before main reads
    /// the first OK false: the post is not reported failed.
    func testPostRefusalReadAfterResentOKIsHeld() {
        var s = RelayAuthState()
        s.sent(event("e1"))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertEqual(receive(&s, "[\"OK\",\"e1\",false,\"auth-required: x\"]"), .none)
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([event("e1")]))
        XCTAssertEqual(receive(&s, "[\"OK\",\"e1\",true,\"\"]"), .none)
        XCTAssertTrue(s.takeRefusal("e1", auto: { true }), "the first OK false is not the answer")
    }

    /// Not signing (a bunker, not own): the refusal is the answer.
    func testRefusalWithoutSignInIsTheAnswer() {
        var s = RelayAuthState()
        s.sent(req("r1"))
        _ = receive(&s, "[\"AUTH\",\"ch\"]", auto: false)
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"r1\",\"auth-required: x\"]", auto: false), .none)
        XCTAssertFalse(s.takeRefusal("r1", auto: { false }))
    }

    /// A refused post on a relay that never sends AUTH: no hold past 10 s.
    /// Signing or resent: held.
    func testPublishHoldNeedsSignInUnderWay() {
        var s = RelayAuthState()
        s.sent(event("e1"))
        XCTAssertEqual(receive(&s, "[\"OK\",\"e1\",false,\"auth-required: x\"]"), .none)
        XCTAssertTrue(s.awaitsRetry("e1", auto: { true }), "the sink still waits for the challenge")
        XCTAssertFalse(s.holdsPublish("e1"), "no challenge: the 10 s timeout ends it")
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertTrue(s.holdsPublish("e1"), "signing")
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([event("e1")]))
        XCTAssertTrue(s.holdsPublish("e1"), "resent, its OK is on its way")
        XCTAssertEqual(receive(&s, "[\"OK\",\"e1\",true,\"\"]"), .none)
        XCTAssertFalse(s.holdsPublish("e1"))
    }

    // MARK: - Forget (groups: a failed send, join or leave never goes out later; Tron #2940)

    /// Bunker: the refused EVENT fails at once (no auto sign-in); a later
    /// "Sign in now" must not send it.
    func testForgottenEventIsNotResentAfterManualSignIn() {
        var s = RelayAuthState()
        let leave = event("lv")
        s.sent(leave)
        s.sent(req("gc-1"))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]", auto: false), .none)
        XCTAssertEqual(receive(&s, "[\"OK\",\"lv\",false,\"auth-required: sign in\"]", auto: false), .none)
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"gc-1\",\"auth-required: private\"]", auto: false), .none)
        XCTAssertFalse(s.awaitsRetry("lv", auto: { false }), "nobody signs: the leave fails now")
        s.forget("lv")
        XCTAssertEqual(s.signManually(), .sign(challenge: "ch"))
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([req("gc-1")]), "only the REQ, not the failed leave")
    }

    /// Key in the app: the deadline fires while AUTH is still signing; the
    /// event failed, so the accepted AUTH must not send it.
    func testForgottenEventIsNotResentWhenSigningFinishesLate() {
        var s = RelayAuthState()
        s.sent(event("jn"))
        XCTAssertEqual(receive(&s, "[\"OK\",\"jn\",false,\"auth-required: sign in\"]"), .none)
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertTrue(s.awaitsRetry("jn", auto: { true }))
        s.forget("jn")
        XCTAssertFalse(s.awaitsRetry("jn", auto: { true }))
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([]))
    }

    /// Forgetting one id leaves the others, and an unknown id changes nothing.
    func testForgetIsPerId() {
        var s = RelayAuthState()
        let b = event("eb")
        s.sent(event("ea")); s.sent(b)
        XCTAssertEqual(receive(&s, "[\"OK\",\"ea\",false,\"auth-required: x\"]"), .none)
        XCTAssertEqual(receive(&s, "[\"OK\",\"eb\",false,\"auth-required: x\"]"), .none)
        s.forget("ea")
        s.forget("nope")
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        s.authSent(id: "a1")
        XCTAssertEqual(receive(&s, "[\"OK\",\"a1\",true,\"\"]"), .resend([b]))
    }

    func testNotOwnRelayNeverSigns() {
        var s = RelayAuthState()
        s.sent(req("p-1"))
        _ = receive(&s, "[\"AUTH\",\"ch\"]", auto: false)
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"p-1\",\"auth-required:\"]", auto: false), .none)
        XCTAssertFalse(s.awaitsRetry("p-1", auto: { false }))
        XCTAssertFalse(s.hasSigned)
    }

    func testOneAuthPerConnectionNoLoop() {
        var s = RelayAuthState()
        s.sent(req("a")); s.sent(req("b"))
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch\"]"), .sign(challenge: "ch"))
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"a\",\"auth-required:\"]"), .none)
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"b\",\"auth-required:\"]"), .none) // shares the sign-in
        XCTAssertEqual(receive(&s, "[\"AUTH\",\"ch2\"]"), .none)                     // a new challenge: no second AUTH
        s.authSent(id: "x")
        XCTAssertEqual(receive(&s, "[\"OK\",\"x\",true,\"\"]"), .resend([req("a"), req("b")]))
        // Closed again after the sign-in: give up, never sign again.
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"a\",\"auth-required: still no\"]"),
                       .giveUp("still refused after sign-in: auth-required: still no", byRelay: true))
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"b\",\"auth-required:\"]"), .none)
        XCTAssertEqual(s.signManually(), .none)
    }

    func testRefusedAuthGivesUpByRelay() {
        var s = RelayAuthState()
        s.sent(req("a"))
        _ = receive(&s, "[\"AUTH\",\"ch\"]")
        _ = receive(&s, "[\"CLOSED\",\"a\",\"auth-required:\"]")
        s.authSent(id: "x")
        XCTAssertEqual(receive(&s, "[\"OK\",\"x\",false,\"restricted: not a member\"]"),
                       .giveUp("refused: restricted: not a member", byRelay: true))
        XCTAssertFalse(s.maySignManually) // the relay said no on this socket
    }

    func testNotSignedIsNotARefusal() {
        var s = RelayAuthState()
        s.sent(req("a"))
        _ = receive(&s, "[\"AUTH\",\"ch\"]")
        _ = receive(&s, "[\"CLOSED\",\"a\",\"auth-required:\"]")
        XCTAssertEqual(s.signFailed(), .giveUp("not signed", byRelay: false))
        // Sign in now may still try on this socket.
        XCTAssertEqual(s.signManually(), .sign(challenge: "ch"))
    }

    func testOtherRefusalsAndUnknownSubsAreIgnored() {
        var s = RelayAuthState()
        s.sent(req("a"))
        var asked = false
        let (t, j) = frame("[\"CLOSED\",\"a\",\"rate-limited: slow down\"]")
        XCTAssertEqual(s.receive(type: t, json: j, auto: { asked = true; return true }), .none)
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"zzz\",\"auth-required:\"]"), .none)
        XCTAssertFalse(asked, "an unrelated refusal must not read the lists or signer")
    }

    func testCloseForgetsAREQ() {
        var s = RelayAuthState()
        s.sent(req("a"))
        s.sent("[\"CLOSE\",\"a\"]")
        _ = receive(&s, "[\"AUTH\",\"ch\"]")
        XCTAssertEqual(receive(&s, "[\"CLOSED\",\"a\",\"auth-required:\"]"), .none)
    }

    func testSubIdReadsWithoutParsingFilters() {
        XCTAssertEqual(RelayAuthState.subId(req("feed-x"), prefix: "[\"REQ\","), "feed-x")
        XCTAssertEqual(RelayAuthState.subId("[\"REQ\",\"a\\\"b\",{}]", prefix: "[\"REQ\","), "a\"b")
        XCTAssertNil(RelayAuthState.subId(event("e"), prefix: "[\"REQ\","))
    }

    func testKeepsAtMostTheCap() {
        var s = RelayAuthState()
        for i in 0..<(RelayAuthState.keep + 5) { s.sent(req("r\(i)")) }
        _ = receive(&s, "[\"AUTH\",\"ch\"]")
        _ = receive(&s, "[\"CLOSED\",\"r0\",\"auth-required:\"]")  // dropped from memory
        _ = receive(&s, "[\"CLOSED\",\"r10\",\"auth-required:\"]")
        s.authSent(id: "x")
        XCTAssertEqual(receive(&s, "[\"OK\",\"x\",true,\"\"]"), .resend([req("r10")]))
    }

    // MARK: - Link + responder

    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var _frames: [String] = []
        var frames: [String] { lock.lock(); defer { lock.unlock() }; return _frames }
        func add(_ s: String) { lock.lock(); _frames.append(s); lock.unlock() }
    }

    private func setUp(signsSilently: Bool, canSign: Bool = true, account: String? = nil,
                       signer: RelayAuthResponder.Signer? = nil) -> (RelayAuthResponder, RelayStatusRecorder, RelayAuthLink, Wire, Wire) {
        let responder = RelayAuthResponder()
        responder.update(.init(account: account ?? me, ownKeys: [RelayStatusBook.key(own)],
                               signsSilently: signsSilently, canSign: canSign))
        let signed = Wire()
        responder.install(signer: signer ?? { _, challenge, who in
            signed.add(challenge)
            return ("auth-\(who.prefix(4))", "[\"AUTH\",{\"id\":\"auth-\(who.prefix(4))\"}]")
        })
        let recorder = RelayStatusRecorder()
        let wire = Wire()
        let link = RelayAuthLink(responder: responder, recorder: recorder) { wire.add($0) }
        return (responder, recorder, link, wire, signed)
    }

    private func waitFor(_ what: String, _ cond: @escaping () -> Bool) {
        let e = expectation(description: what)
        func poll(_ n: Int) {
            if cond() { e.fulfill(); return }
            guard n > 0 else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { poll(n - 1) }
        }
        poll(300)
        wait(for: [e], timeout: 4)
    }

    func testOwnRelaySignsAndResendsAndRecords() {
        let (_, recorder, link, wire, _) = setUp(signsSilently: true)
        link.newSocket(url: own)
        link.sent(req("feed-1"))
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required: pay\"]")
        waitFor("AUTH sent") { wire.frames.first?.hasPrefix("[\"AUTH\"") == true }
        XCTAssertNotNil(link.signedAccount)
        link.receive("[\"OK\",\"auth-aaaa\",true,\"\"]")
        XCTAssertEqual(wire.frames.count, 2)
        XCTAssertEqual(wire.frames.last, req("feed-1"))
        XCTAssertEqual(recorder.status(own)?.signIn, .signedIn)
    }

    func testLookupRelayNeverSignsNotEvenSignInNow() {
        let (responder, _, link, wire, signed) = setUp(signsSilently: true)
        link.newSocket(url: lookup)
        link.sent(req("p"))
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"p\",\"auth-required:\"]")
        XCTAssertFalse(responder.canSignInNow(lookup))
        XCTAssertFalse(responder.signInNow(lookup))
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(wire.frames.isEmpty)
        XCTAssertTrue(signed.frames.isEmpty)
    }

    func testBunkerWaitsForSignInNow() {
        let (responder, _, link, wire, signed) = setUp(signsSilently: false)
        link.newSocket(url: own)
        link.sent(req("feed-1"))
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required:\"]")
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(signed.frames.isEmpty, "a bunker is never prompted on its own")
        XCTAssertTrue(responder.canSignInNow(own))
        XCTAssertTrue(responder.signInNow(own))
        waitFor("AUTH sent") { wire.frames.count == 1 }
        XCTAssertFalse(responder.signInNow(own), "one AUTH per connection")
        link.receive("[\"OK\",\"auth-aaaa\",true,\"\"]")
        XCTAssertEqual(wire.frames.last, req("feed-1"))
    }

    func testReadOnlyNeverSignsAndIsNotRefused() {
        let (responder, recorder, link, _, signed) = setUp(signsSilently: false, canSign: false)
        link.newSocket(url: own)
        link.sent(req("feed-1"))
        recorder.frame(own, "[\"AUTH\",\"ch\"]")
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required:\"]")
        XCTAssertFalse(responder.canSignInNow(own))
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(signed.frames.isEmpty)
        XCTAssertEqual(recorder.status(own)?.signIn, .asked)
    }

    func testSignerDeclinesStaysAskedAndGivesUpForTheRun() {
        let (responder, recorder, link, wire, _) = setUp(signsSilently: true, signer: { _, _, _ in nil })
        link.newSocket(url: own)
        link.sent(req("feed-1"))
        recorder.frame(own, "[\"AUTH\",\"ch\"]")
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required:\"]")
        waitFor("given up") { !responder.signsAutomatically(self.own) }
        XCTAssertTrue(wire.frames.isEmpty)
        XCTAssertEqual(recorder.status(own)?.signIn, .asked, "never signed is not 'Sign-in refused'")
        // The next socket doesn't ask the signer again on its own.
        link.newSocket(url: own)
        link.sent(req("feed-2"))
        link.receive("[\"AUTH\",\"ch2\"]")
        link.receive("[\"CLOSED\",\"feed-2\",\"auth-required:\"]")
        XCTAssertFalse(link.signedAccount != nil)
        // Sign in now clears the give-up.
        XCTAssertTrue(responder.signInNow(own))
    }

    func testRelayRefusalIsRecorded() {
        let (responder, recorder, link, wire, _) = setUp(signsSilently: true)
        link.newSocket(url: own)
        link.sent(req("feed-1"))
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required:\"]")
        waitFor("AUTH sent") { wire.frames.count == 1 }
        link.receive("[\"OK\",\"auth-aaaa\",false,\"restricted: pay first\"]")
        XCTAssertEqual(recorder.status(own)?.signIn, .refused)
        XCTAssertFalse(responder.signsAutomatically(own))
    }

    func testSocketDialledForAnotherAccountNeverSigns() {
        let (responder, recorder, link, wire, signed) = setUp(signsSilently: true)
        link.newSocket(url: own)          // dialled as `me`
        responder.update(.init(account: other, ownKeys: [RelayStatusBook.key(own)], signsSilently: true, canSign: true))
        link.sent(req("feed-1"))
        recorder.frame(own, "[\"AUTH\",\"ch\"]")
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required:\"]")
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(signed.frames.isEmpty)
        XCTAssertTrue(wire.frames.isEmpty)
        XCTAssertNil(link.signedAccount)
        XCTAssertTrue(responder.signsAutomatically(own), "no give-up written for the new account")
        XCTAssertEqual(recorder.status(own)?.signIn, .asked)
    }

    func testStaleSignatureIsDropped() {
        let gate = DispatchSemaphore(value: 0)
        let (_, _, link, wire, _) = setUp(signsSilently: true, signer: { _, _, _ in
            await Task.detached { gate.wait() }.value
            return ("x", "[\"AUTH\",{}]")
        })
        link.newSocket(url: own)
        link.sent(req("feed-1"))
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required:\"]")
        link.closed()                      // redialled / disconnected while signing
        gate.signal()
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertTrue(wire.frames.isEmpty)
    }

    /// A group join cancelled while the signer works takes its relay out
    /// of the lists: the finished AUTH must not go to that relay.
    func testRelayLeavingTheListsWhileSigningGetsNoAuth() {
        let gate = DispatchSemaphore(value: 0)
        let (responder, _, link, wire, _) = setUp(signsSilently: true, signer: { _, _, _ in
            await Task.detached { gate.wait() }.value
            return ("x", "[\"AUTH\",{}]")
        })
        link.newSocket(url: own)
        link.sent(req("feed-1"))
        link.receive("[\"AUTH\",\"ch\"]")
        link.receive("[\"CLOSED\",\"feed-1\",\"auth-required:\"]")
        responder.update(.init(account: me, ownKeys: [], signsSilently: true, canSign: true))
        gate.signal()
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertTrue(wire.frames.isEmpty)
    }

    func testDMReadNotSignedStaysAsked() {
        let recorder = RelayStatusRecorder()
        recorder.dmReadAuth(own, .sign(challenge: "ch"))
        recorder.dmReadAuth(own, .giveUp(DMReadAuth.notSigned))
        XCTAssertEqual(recorder.status(own)?.signIn, .asked, "a read-only account is not refused")
        recorder.dmReadAuth(lookup, .sign(challenge: "ch"))
        recorder.dmReadAuth(lookup, .giveUp("AUTH refused: no"))
        XCTAssertEqual(recorder.status(lookup)?.signIn, .refused)
    }

    /// Bunker DM read (Logen 11-30): marked "Asks to sign in"; Sign in now
    /// shows even with no feed socket open, and one tap allows one DM read.
    func testBunkerDMReadWaitsForSignInNow() {
        let (responder, recorder, _, _, _) = setUp(signsSilently: false)
        let dmOnly = "wss://inbox.example"   // a DM relay, not in the feed's own list
        recorder.dmReadAuth(dmOnly, .ask)
        XCTAssertEqual(recorder.status(dmOnly)?.signIn, .asked)
        XCTAssertFalse(responder.canSignInNow(dmOnly))
        let taps = Wire()
        responder.dmReadAsked(account: me, url: dmOnly) { url, _ in taps.add(url) }
        XCTAssertTrue(responder.canSignInNow(dmOnly))
        XCTAssertFalse(responder.takeDMReadAllowance(account: me, url: dmOnly), "nothing signs before the tap")
        XCTAssertTrue(responder.signInNow(dmOnly))
        XCTAssertEqual(taps.frames, [dmOnly])
        XCTAssertFalse(responder.canSignInNow(dmOnly))
        XCTAssertFalse(responder.signInNow(dmOnly), "one tap signs in once")
        XCTAssertTrue(responder.takeDMReadAllowance(account: me, url: dmOnly + "/"))
        XCTAssertFalse(responder.takeDMReadAllowance(account: me, url: dmOnly))
    }

    func testReadOnlyDMReadHasNoButton() {
        let (responder, _, _, _, _) = setUp(signsSilently: false, canSign: false)
        responder.dmReadAsked(account: me, url: own) { _, _ in XCTFail("read-only never signs") }
        XCTAssertFalse(responder.canSignInNow(own))
        XCTAssertFalse(responder.signInNow(own))
    }

    func testDMReadAskForAnotherAccountHasNoButton() {
        let (responder, _, _, _, _) = setUp(signsSilently: false)
        responder.dmReadAsked(account: String(repeating: "b", count: 64), url: own) { _, _ in XCTFail("other account") }
        XCTAssertFalse(responder.canSignInNow(own))
    }
}
