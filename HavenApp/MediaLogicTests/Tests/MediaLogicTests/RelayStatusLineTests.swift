import XCTest
@testable import MediaLogic

/// The Relays page's dot and words per relay (A-O10), as Android's
/// RelayStatusLineTest (D-O10).
final class RelayStatusLineTests: XCTestCase {
    private let r = "wss://relay.example"
    private var now = Date(timeIntervalSince1970: 1_000)

    private func book() -> RelayStatusBook { RelayStatusBook(clock: { [unowned self] in self.now }) }

    func testOnlineWithSpeed() {
        var b = book()
        b.dialing(r); b.opened(r, handshakeMs: 120)
        let line = RelayStatusLine.line(b[r], probe: nil)
        XCTAssertEqual(line, .init(dot: .green, text: "Online · 120 ms", online: true, signedIn: false))
    }

    func testTheProbeSpeedWinsAndSlowIsYellow() {
        var b = book()
        b.dialing(r); b.opened(r, handshakeMs: 120)
        let line = RelayStatusLine.line(b[r], probe: .init(ms: 720))
        XCTAssertEqual(line.dot, .yellow)
        XCTAssertEqual(line.text, "Slow · 720 ms")
        XCTAssertTrue(line.online)
    }

    func testAProbeAnswerAloneIsOnline() {
        XCTAssertEqual(RelayStatusLine.line(nil, probe: .init(ms: 90)).text, "Online · 90 ms")
    }

    func testConnectingAndChecking() {
        var b = book()
        b.dialing(r)
        XCTAssertEqual(RelayStatusLine.line(b[r], probe: nil).text, "Connecting")
        XCTAssertEqual(RelayStatusLine.line(nil, probe: .init(checking: true)).dot, .yellow)
    }

    func testNotAnsweringSaysWhy() {
        var b = book()
        b.dialing(r); b.failed(r, why: "timed out")
        let line = RelayStatusLine.line(b[r], probe: nil)
        XCTAssertEqual(line.dot, .red)
        XCTAssertEqual(line.text, "Not answering · timed out")
        XCTAssertEqual(RelayStatusLine.line(nil, probe: .init(why: "refused")).text, "Not answering · refused")
    }

    func testUnknownIsGrey() {
        XCTAssertEqual(RelayStatusLine.line(nil, probe: nil), .init(dot: .grey, text: "Not checked yet", online: false, signedIn: false))
    }

    func testSwitchedOffGreysTheDotButKeepsTheWords() {
        let line = RelayStatusLine.line(nil, probe: .init(ms: 90), on: false)
        XCTAssertEqual(line.dot, .grey)
        XCTAssertEqual(line.text, "Online · 90 ms")
    }

    func testSignInWordsAndBadge() {
        var b = book()
        b.dialing(r); b.opened(r, handshakeMs: 40)
        b.signInAsked(r)
        XCTAssertEqual(RelayStatusLine.line(b[r], probe: nil).text, "Asks to sign in")
        XCTAssertEqual(RelayStatusLine.signInText(b[r]), "Asks to sign in")
        b.signedIn(r)
        let line = RelayStatusLine.line(b[r], probe: nil)
        XCTAssertTrue(line.signedIn)
        XCTAssertEqual(line.text, "Online · 40 ms")
        XCTAssertEqual(RelayStatusLine.signInText(b[r]), "Signed in")
        b.signInRefused(r, why: "restricted: paid only")
        XCTAssertEqual(RelayStatusLine.line(b[r], probe: nil).text, "Sign-in refused")
        XCTAssertEqual(RelayStatusLine.signInText(b[r]), "Refused: restricted: paid only")
        XCTAssertEqual(RelayStatusLine.signInText(nil), "Not asked")
    }

    func testSummary() {
        XCTAssertNil(RelayStatusLine.summary([:]))
        XCTAssertEqual(RelayStatusLine.summary(["a": true, "b": true])?.text, "2 of 2 relays online")
        XCTAssertEqual(RelayStatusLine.summary(["a": true, "b": true])?.dot, .green)
        XCTAssertEqual(RelayStatusLine.summary(["a": true, "b": false])?.dot, .yellow)
        XCTAssertEqual(RelayStatusLine.summary(["a": false, "b": false])?.text, "0 of 2 relays online")
        XCTAssertEqual(RelayStatusLine.summary(["a": false, "b": false])?.dot, .red)
    }

    func testLogNewestFirstWithRepeats() {
        var b = book()
        b.dialing(r); b.opened(r, handshakeMs: nil)
        now += 60
        b.notice(r, "slow down"); b.notice(r, "slow down"); b.notice(r, "slow down")
        let lines = RelayStatusLine.logLines(b[r]) { "\(Int($0.timeIntervalSince1970))" }
        XCTAssertEqual(lines, ["1060 Notice: slow down (×3)", "1000 Connected"])
        XCTAssertEqual(RelayStatusLine.logLines(nil) { _ in "" }, [])
    }
}
