import XCTest
@testable import MediaLogic

/// relay.nostr.net writes `ERROR: auth-required: ...` (seen 2026-12-27).
final class AuthRequiredTests: XCTestCase {
    private let loose = "ERROR: auth-required: sign in"

    func testWhichWordsAskForASignIn() {
        for yes in ["auth-required: x", "auth-required", loose, "error:auth-required: x", " ERROR:  AUTH-REQUIRED: x"] {
            XCTAssertTrue(AuthRequired.asks(yes), yes)
        }
        for no in ["", "ERROR: blocked", "restricted: members", "no auth-required here", "blocked: you ignored auth-required: twice",
                   "we say auth-required: when full", "ERROR: auth-required"] {
            XCTAssertFalse(AuthRequired.asks(no), no)
        }
        XCTAssertFalse(AuthRequired.asks(nil))
        XCTAssertFalse(AuthRequired.first(loose))
    }

    func testTheMessageReadSignsInToYourOwnRelayOnly() {
        for own in [true, false] {
            var auth = DMReadAuth(mayAuth: own)
            auth.sent(subId: "a", req: "[\"REQ\",\"a\",{}]")
            XCTAssertEqual(auth.receive(type: "AUTH", json: ["AUTH", "c1"]), .none)
            XCTAssertEqual(auth.receive(type: "CLOSED", json: ["CLOSED", "a", loose]), own ? .sign(challenge: "c1") : .none)
        }
        // A remote signer is still never asked without a tap.
        var bunker = DMReadAuth(mayAuth: true, auto: false)
        bunker.sent(subId: "a", req: "[\"REQ\",\"a\",{}]")
        _ = bunker.receive(type: "AUTH", json: ["AUTH", "c1"])
        XCTAssertEqual(bunker.receive(type: "CLOSED", json: ["CLOSED", "a", loose]), .ask)
    }

    func testTheOtherReadsKeepTheirRuleToo() {
        for own in [true, false] {
            var state = RelayAuthState()
            state.sent("[\"REQ\",\"a\",{}]")
            _ = state.receive(type: "CLOSED", json: ["CLOSED", "a", loose], auto: { own })
            XCTAssertEqual(state.receive(type: "AUTH", json: ["AUTH", "c1"], auto: { own }), own ? .sign(challenge: "c1") : .none)
        }
    }

    /// Sending: someone else's relay gets a sign-in for the standard words only.
    func testSendingAsksTheRelaysOwner() throws {
        let send = try AppSource.part(of: "Services/DM/DMService+Publishing.swift", from: "static func asksToSignIn", to: "\n    }\n")
        XCTAssertTrue(send.contains("own ? AuthRequired.asks(note) : AuthRequired.first(note)"))
    }
}
