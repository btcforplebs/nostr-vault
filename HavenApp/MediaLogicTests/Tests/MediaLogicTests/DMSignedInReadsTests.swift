import XCTest
@testable import MediaLogic

/// A remote signer's sign-in lasts over several DM fetches (#1744).
final class DMSignedInReadsTests: XCTestCase {
    private final class Socket {}

    private func signedIn() -> DMReadAuth {
        var auth = DMReadAuth(mayAuth: true, auto: false)
        auth.sent(subId: "s1", req: "REQ1")
        _ = auth.receive(type: "AUTH", json: ["AUTH", "c1"])
        XCTAssertEqual(auth.receive(type: "CLOSED", json: ["CLOSED", "s1", "auth-required: x"]), .ask)
        XCTAssertEqual(auth.signManually(), .sign(challenge: "c1"))
        XCTAssertTrue(auth.isSigning)
        auth.authSent(id: "a1")
        XCTAssertFalse(auth.isSigning)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertEqual(auth.receive(type: "OK", json: ["OK", "a1", true, ""]), .resend(["REQ1"]))
        return auth
    }

    func testAnotherReadOnASignedInConnectionAsksNothing() {
        var auth = signedIn()
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(auth.endRead(), ["s1"])
        auth.beginReuse()
        auth.sent(subId: "s2", req: "REQ2")
        XCTAssertEqual(auth.receive(type: "EOSE", json: ["EOSE", "s2"]), .none)
        XCTAssertEqual(auth.endRead(), ["s2"])
        XCTAssertTrue(auth.isSignedIn)
    }

    /// The relay let the sign-in run out: dial again next time, and never
    /// sign by itself. Not a refusal, so the relay isn't given up on.
    func testSignInEndedOnAKeptConnection() {
        var auth = signedIn()
        _ = auth.endRead()
        auth.beginReuse()
        auth.sent(subId: "s2", req: "REQ2")
        _ = auth.receive(type: "AUTH", json: ["AUTH", "c2"])
        XCTAssertEqual(auth.receive(type: "CLOSED", json: ["CLOSED", "s2", "auth-required: x"]), .signInEnded)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertFalse(auth.maySignManually)
    }

    func testClosedAgainOnTheFirstReadStillGivesUp() {
        var auth = signedIn()
        XCTAssertEqual(auth.receive(type: "CLOSED", json: ["CLOSED", "s1", "auth-required: x"]),
                       .giveUp("still closed after AUTH: auth-required: x"))
    }

    /// Tapped, but the app wasn't in front when the challenge came: nothing
    /// was asked, so nothing is waited for, and a tap can still sign.
    func testSignerNeverAskedIsNotSigning() {
        var auth = DMReadAuth(mayAuth: true, auto: true)
        auth.sent(subId: "s1", req: "REQ1")
        XCTAssertTrue(auth.mayStillAsk)
        _ = auth.receive(type: "AUTH", json: ["AUTH", "c1"])
        XCTAssertEqual(auth.receive(type: "CLOSED", json: ["CLOSED", "s1", "auth-required: x"]), .sign(challenge: "c1"))
        XCTAssertFalse(auth.mayStillAsk)
        auth.signNotAsked()
        XCTAssertFalse(auth.isSigning)
        XCTAssertFalse(auth.isAuthenticating)
        XCTAssertEqual(auth.signManually(), .sign(challenge: "c1"))
        auth.authSent(id: "a1")
        // Once sent, it can't be taken back.
        auth.signNotAsked()
        XCTAssertTrue(auth.isAuthenticating)
    }

    func testKeptPerAccountAndRelay() {
        var reads = DMSignedInReads<Socket>()
        let a = Socket()
        XCTAssertNil(reads.keep(a, account: "me", url: "wss://Auth.example/"))
        XCTAssertNil(reads.take(account: "other", url: "wss://auth.example"))
        XCTAssertNil(reads.take(account: "me", url: "wss://else.example"))
        XCTAssertTrue(reads.take(account: "me", url: "wss://auth.example") === a)
        // Handed over: two reads never share one connection.
        XCTAssertNil(reads.take(account: "me", url: "wss://auth.example"))
    }

    func testReplacedLostAndClosed() {
        var reads = DMSignedInReads<Socket>()
        let a = Socket(), b = Socket(), c = Socket()
        _ = reads.keep(a, account: "me", url: "wss://r")
        XCTAssertTrue(reads.keep(b, account: "me", url: "wss://r") === a)
        _ = reads.keep(c, account: "me", url: "wss://q")
        reads.forget { $0 === b }
        XCTAssertNil(reads.take(account: "me", url: "wss://r"))
        let closed = reads.removeAll()
        XCTAssertEqual(closed.count, 1)
        XCTAssertTrue(closed.first === c)
        XCTAssertTrue(reads.isEmpty)
    }
}
