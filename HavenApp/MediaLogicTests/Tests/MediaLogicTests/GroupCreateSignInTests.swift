import XCTest
@testable import MediaLogic

/// A signer account's Create tap on a relay that wants a sign-in first
/// (`GroupCreateSignIn`, `RelayAuthLink.signInForRefused`): one signer ask,
/// one resend, nothing for anything else.
final class GroupCreateSignInTests: XCTestCase {
    private let own = "wss://groups.example"
    private let me = String(repeating: "a", count: 64)
    private let create = "[\"EVENT\",{\"id\":\"c1\",\"kind\":9007,\"content\":\"\"}]"
    private let refusal = "[\"OK\",\"c1\",false,\"auth-required: must authenticate before creating a group\"]"

    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var _frames: [String] = []
        var frames: [String] { lock.lock(); defer { lock.unlock() }; return _frames }
        func add(_ s: String) { lock.lock(); _frames.append(s); lock.unlock() }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
        func set(_ v: Bool) { lock.lock(); on = v; lock.unlock() }
    }

    /// `signs`: the signer's answer (nil declines); `signsWhen` overrides it
    /// and can change between taps; `hangs`: it never answers.
    private func link(signsSilently: Bool = false, own isOwn: Bool = true, signs: Bool = true,
                      signsWhen: Flag? = nil, hangs: Bool = false) -> (RelayAuthLink, Wire, Wire) {
        let responder = RelayAuthResponder()
        responder.update(.init(account: me, ownKeys: isOwn ? [RelayStatusBook.key(own)] : [],
                               signsSilently: signsSilently, canSign: true))
        let asked = Wire()
        responder.install(signer: { _, challenge, _ in
            asked.add(challenge)
            if hangs { try? await Task.sleep(nanoseconds: 60_000_000_000) }
            return (signsWhen?.value ?? signs) ? ("auth-1", "[\"AUTH\",{\"id\":\"auth-1\"}]") : nil
        })
        let wire = Wire()
        let link = RelayAuthLink(responder: responder, recorder: RelayStatusRecorder()) { wire.add($0) }
        link.newSocket(url: own)
        return (link, wire, asked)
    }

    /// The relay's way (pyramid): the create goes out, then AUTH and the refusal.
    private func refused(_ link: RelayAuthLink) {
        link.sent(create)
        link.receive("[\"AUTH\",\"ch1\"]")
        link.receive(refusal)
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

    // MARK: - The tap's ask

    func testSignerApprovesThenTheCreateGoesOutOnceMore() {
        let (link, wire, asked) = link()
        refused(link)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertTrue(asked.frames.isEmpty, "a signer account is never asked by itself")
        XCTAssertFalse(link.awaitsRetry("c1"))

        XCTAssertTrue(link.signInForRefused("c1"))
        waitFor("AUTH sent") { wire.frames.first?.hasPrefix("[\"AUTH\"") == true }
        XCTAssertEqual(asked.frames, ["ch1"], "the signer app is asked once, for this challenge")
        XCTAssertEqual(link.signInProgress, .signing)
        XCTAssertTrue(link.awaitsRetry("c1"), "the create's answer now waits for the resend")
        XCTAssertFalse(link.signInForRefused("c1"), "never a second ask on the same tap")

        link.receive("[\"OK\",\"auth-1\",true,\"\"]")
        XCTAssertEqual(wire.frames, ["[\"AUTH\",{\"id\":\"auth-1\"}]", create], "the create goes out once more")
        XCTAssertEqual(link.signInProgress, .signedIn)
        XCTAssertNil(GroupCreateSignIn.verdict(link.signInProgress, elapsed: 5, settled: 5), "waits for the resent create's OK")
        link.receive("[\"OK\",\"c1\",true,\"\"]")
        XCTAssertEqual(asked.frames.count, 1)
        XCTAssertEqual(wire.frames.count, 2, "no loop")
    }

    func testSignerDeclines() {
        let (link, wire, asked) = link(signs: false)
        refused(link)
        XCTAssertTrue(link.signInForRefused("c1"))
        waitFor("declined") { link.signInProgress == .notSigned }
        XCTAssertEqual(asked.frames.count, 1)
        XCTAssertTrue(wire.frames.isEmpty, "no AUTH and no resend")
        XCTAssertEqual(GroupCreateSignIn.verdict(.notSigned, elapsed: 2, settled: 0), GroupCreateSignIn.needed)
        XCTAssertFalse(link.signInForRefused("c1"), "the same tap doesn't ask again")
    }

    /// The relay's connection stays open between taps (the account has
    /// another group there). After a decline the next Create tap asks again,
    /// and once approved its create goes out once more (Tron, #4561).
    func testSecondTapAfterDeclineAsksAgainOnTheSameConnection() {
        let signs = Flag()
        let (link, wire, asked) = link(signsWhen: signs)
        refused(link)
        XCTAssertTrue(link.signInForRefused("c1"))
        waitFor("declined") { link.signInProgress == .notSigned }
        link.forget("c1") // the first tap failed: its create is withdrawn

        signs.set(true)
        let second = "[\"EVENT\",{\"id\":\"c2\",\"kind\":9007,\"content\":\"\"}]"
        link.sent(second)
        link.receive("[\"OK\",\"c2\",false,\"auth-required: must authenticate before creating a group\"]")
        XCTAssertFalse(link.awaitsRetry("c2"), "nobody signs in by themselves")
        XCTAssertTrue(link.signInForRefused("c2"), "the second tap asks the signer again")
        waitFor("AUTH sent") { wire.frames.first?.hasPrefix("[\"AUTH\"") == true }
        XCTAssertEqual(asked.frames.count, 2, "one ask per tap")
        XCTAssertFalse(link.signInForRefused("c2"), "never twice on the same tap")
        link.receive("[\"OK\",\"auth-1\",true,\"\"]")
        XCTAssertEqual(wire.frames, ["[\"AUTH\",{\"id\":\"auth-1\"}]", second], "only the second create goes out, once")
    }

    /// A relay that turned the sign-in itself down isn't asked again on that connection.
    func testRelayRefusedSignInIsNotAskedAgainOnThatConnection() {
        let (link, wire, asked) = link()
        refused(link)
        XCTAssertTrue(link.signInForRefused("c1"))
        waitFor("AUTH sent") { !wire.frames.isEmpty }
        link.receive("[\"OK\",\"auth-1\",false,\"restricted: not today\"]")
        XCTAssertEqual(link.signInProgress, .refused)
        link.forget("c1")
        link.sent("[\"EVENT\",{\"id\":\"c2\",\"kind\":9007,\"content\":\"\"}]")
        link.receive("[\"OK\",\"c2\",false,\"auth-required: must authenticate before creating a group\"]")
        XCTAssertFalse(link.signInForRefused("c2"))
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(asked.frames.count, 1)
        XCTAssertEqual(wire.frames.count, 1, "only the first AUTH")
    }

    func testSignerNeverAnswers() {
        let (link, wire, _) = link(hangs: true)
        refused(link)
        XCTAssertTrue(link.signInForRefused("c1"))
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(link.signInProgress, .signing)
        XCTAssertTrue(link.holdsPublish("c1"), "the connection is kept while the signer is asked")
        XCTAssertTrue(wire.frames.isEmpty)
        XCTAssertNil(GroupCreateSignIn.verdict(.signing, elapsed: GroupCreateSignIn.cap - 1, settled: 90))
        XCTAssertEqual(GroupCreateSignIn.verdict(.signing, elapsed: GroupCreateSignIn.cap, settled: 95), GroupCreateSignIn.needed)
    }

    func testRelayRefusesAgainAfterSignIn() {
        let (link, wire, asked) = link()
        refused(link)
        XCTAssertTrue(link.signInForRefused("c1"))
        waitFor("AUTH sent") { !wire.frames.isEmpty }
        link.receive("[\"OK\",\"auth-1\",true,\"\"]")
        link.receive(refusal) // the resent create, refused again
        XCTAssertEqual(link.signInProgress, .refused)
        XCTAssertFalse(link.awaitsRetry("c1"), "its refusal is the answer now")
        XCTAssertFalse(link.signInForRefused("c1"))
        XCTAssertEqual(asked.frames.count, 1)
        XCTAssertEqual(wire.frames.count, 2, "sent once more, never a third time")
        XCTAssertNil(GroupCreateSignIn.verdict(.refused, elapsed: 3, settled: 0.5), "waits for the relay's own words")
        XCTAssertEqual(GroupCreateSignIn.verdict(.refused, elapsed: 4, settled: 1), GroupCreateSignIn.refused)

        var send = GroupSend(eventId: "c1", duplicateIsSent: false)
        var ask = GroupCreateSignIn()
        XCTAssertTrue(ask.shouldAsk(.ok(eventId: "c1", accepted: false, message: "auth-required: x"), willResend: false))
        XCTAssertFalse(ask.shouldAsk(.ok(eventId: "c1", accepted: false, message: "auth-required: x"), willResend: false))
        XCTAssertEqual(send.record(.ok(eventId: "c1", accepted: false, message: "auth-required: must authenticate before creating a group"),
                                   willResend: false), .failed("Must authenticate before creating a group"))
    }

    // MARK: - Nothing else changes

    func testKeyInVaultSignsByItselfAndIsNeverAskedAgain() {
        let (link, wire, asked) = link(signsSilently: true)
        refused(link)
        waitFor("auto AUTH") { !wire.frames.isEmpty }
        XCTAssertTrue(link.awaitsRetry("c1"), "as today: it signs in by itself")
        XCTAssertFalse(link.signInForRefused("c1"), "the signer-app path is not for a key in the app")
        link.receive("[\"OK\",\"auth-1\",true,\"\"]")
        XCTAssertEqual(wire.frames.last, create)
        XCTAssertEqual(asked.frames.count, 1)
    }

    func testNoOtherRequestAsksTheSigner() {
        let (link, wire, asked) = link()
        // A read refused for sign-in on the same relay.
        link.sent("[\"REQ\",\"chat\",{\"kinds\":[9]}]")
        link.receive("[\"AUTH\",\"ch1\"]")
        link.receive("[\"CLOSED\",\"chat\",\"auth-required: members only\"]")
        // A send the relay never refused.
        link.sent("[\"EVENT\",{\"id\":\"m1\",\"kind\":9,\"content\":\"hi\"}]")
        XCTAssertFalse(link.signInForRefused("m1"), "only an event the relay refused for sign-in")
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(asked.frames.isEmpty)
        XCTAssertTrue(wire.frames.isEmpty)
    }

    func testNotForARelayOutsideTheAccountsLists() {
        let (link, wire, asked) = link(own: false)
        refused(link)
        XCTAssertFalse(link.signInForRefused("c1"))
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(asked.frames.isEmpty)
        XCTAssertTrue(wire.frames.isEmpty)
    }

    func testAskOnlyForAnAuthRequiredRefusalNobodyResends() {
        var ask = GroupCreateSignIn()
        XCTAssertFalse(ask.shouldAsk(.ok(eventId: "c1", accepted: true, message: ""), willResend: false))
        XCTAssertFalse(ask.shouldAsk(.ok(eventId: "c1", accepted: false, message: "restricted: members only"), willResend: false))
        XCTAssertFalse(ask.shouldAsk(.ok(eventId: "c1", accepted: false, message: "auth-required: x"), willResend: true),
                       "a key in the app is already signing in")
        XCTAssertFalse(ask.shouldAsk(.closed(subscription: "s", message: "auth-required: x"), willResend: false))
        XCTAssertFalse(ask.asked)
        XCTAssertTrue(ask.shouldAsk(.ok(eventId: "c1", accepted: false, message: "auth-required: x"), willResend: false))
        XCTAssertTrue(ask.asked)
    }

    func testVerdicts() {
        XCTAssertEqual(GroupCreateSignIn.verdict(.none, elapsed: 0.3, settled: 0.3), GroupCreateSignIn.needed, "the connection dropped")
        XCTAssertEqual(GroupCreateSignIn.verdict(.signedIn, elapsed: GroupCreateSignIn.cap, settled: 1), GroupSend.timedOut)
        var send = GroupSend(eventId: "c1")
        XCTAssertEqual(send.fail(GroupCreateSignIn.needed), .failed(GroupCreateSignIn.needed))
        XCTAssertNil(send.fail("again"), "decided once")
    }
}
