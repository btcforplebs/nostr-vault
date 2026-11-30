import XCTest
@testable import MediaLogic

/// The per-relay status store behind the Relays page (A-O8).
final class RelayStatusBookTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_000)
    private func book(maxRelays: Int = RelayStatusBook.maxRelays) -> RelayStatusBook {
        RelayStatusBook(clock: { [unowned self] in self.now }, maxRelays: maxRelays)
    }

    func testOneSpellingPerRelay() {
        var b = book()
        b.dialing("wss://Relay.Example.com/")
        b.opened(" wss://relay.example.com ", handshakeMs: 120)
        XCTAssertEqual(b.all.count, 1)
        XCTAssertEqual(b["wss://relay.example.com"]?.link, .online)
        XCTAssertEqual(b["wss://relay.example.com"]?.speedMs, 120)
    }

    func testDialOpenCloseWalksTheLink() {
        var b = book()
        let r = "wss://a.example"
        b.dialing(r)
        XCTAssertEqual(b[r]?.link, .connecting)
        b.opened(r, handshakeMs: 80)
        XCTAssertEqual(b[r]?.link, .online)
        XCTAssertEqual(b[r]?.connectedSince, now)
        now += 60
        b.closed(r, why: nil)
        XCTAssertEqual(b[r]?.link, .offline)
        XCTAssertNil(b[r]?.connectedSince)
        XCTAssertNil(b[r]?.lastError)
        XCTAssertEqual(b[r]?.log.map(\.text), ["Connected · 80 ms", "Closed"])
    }

    /// Feed, DM and look-up sockets share a relay: it stays online, and keeps
    /// its first connect time, until the last one closes.
    func testOnlineWhileAnySocketIsOpen() {
        var b = book()
        let r = "wss://a.example"
        b.dialing(r); b.opened(r, handshakeMs: 50)
        let since = now
        now += 10
        b.dialing(r); b.opened(r, handshakeMs: 70)
        XCTAssertEqual(b[r]?.openSockets, 2)
        XCTAssertEqual(b[r]?.connectedSince, since)
        XCTAssertEqual(b[r]?.speedMs, 70)
        b.closed(r, why: "timed out")
        XCTAssertEqual(b[r]?.link, .online)
        XCTAssertEqual(b[r]?.lastError, "timed out")
        b.closed(r, why: "timed out")
        XCTAssertEqual(b[r]?.link, .offline)
        XCTAssertEqual(b[r]?.log.map(\.text), ["Connected · 50 ms", "Dropped: timed out"])
    }

    func testClosingWhileAnotherDialsShowsConnecting() {
        var b = book()
        let r = "wss://a.example"
        b.dialing(r); b.opened(r, handshakeMs: nil)
        b.dialing(r)
        b.closed(r, why: nil)
        XCTAssertEqual(b[r]?.link, .connecting)
        b.dialDropped(r)
        XCTAssertEqual(b[r]?.link, .offline)
    }

    func testAFailedDialKeepsTheReason() {
        var b = book()
        let r = "wss://down.example"
        b.dialing(r)
        b.failed(r, why: "The request timed out.")
        XCTAssertEqual(b[r]?.link, .offline)
        XCTAssertEqual(b[r]?.lastError, "The request timed out.")
        XCTAssertEqual(b[r]?.lastErrorAt, now)
        XCTAssertEqual(b[r]?.log.last?.text, "Not answering: The request timed out.")
    }

    /// A close or failure we never saw open is not a drop.
    func testACloseWithNoOpenSocketChangesNothing() {
        var b = book()
        let r = "wss://a.example"
        b.closed(r, why: "x")
        XCTAssertEqual(b[r]?.link, .offline)
        XCTAssertEqual(b[r]?.log, [])
        XCTAssertNil(b[r]?.lastError)
    }

    func testProbeSetsSpeedOrError() {
        var b = book()
        b.probed("wss://a.example", ms: 320)
        XCTAssertEqual(b["wss://a.example"]?.speedMs, 320)
        b.probeFailed("wss://b.example", why: "No answer in 6 s")
        XCTAssertEqual(b["wss://b.example"]?.lastError, "No answer in 6 s")
        XCTAssertEqual(b["wss://b.example"]?.log.last?.text, "Check failed: No answer in 6 s")
    }

    func testFramesWorthKeeping() {
        var b = book()
        let r = "wss://paid.example"
        b.frame(r, #"["EVENT","s",{"id":"x"}]"#)
        b.frame(r, #"["EOSE","s"]"#)
        b.frame(r, #"["CLOSED","s",""]"#)
        b.frame(r, #"["OK","id",true,""]"#)
        XCTAssertNil(b[r], "nothing worth keeping, no entry")
        b.frame(r, #"["NOTICE","rate limited"]"#)
        b.frame(r, #"["OK","id",false,"blocked: not on whitelist"]"#)
        b.frame(r, #"["CLOSED","s","error: too many filters"]"#)
        XCTAssertEqual(b[r]?.log.map(\.text), [
            "Notice: rate limited",
            "Post refused: blocked: not on whitelist",
            "Closed: error: too many filters",
        ])
        XCTAssertEqual(b[r]?.signIn, .notAsked)
    }

    func testFrameTypeIsReadFromTheFirstBytes() {
        XCTAssertEqual(RelayStatusBook.frameType(#"["NOTICE","x"]"#), "NOTICE")
        XCTAssertEqual(RelayStatusBook.frameType(#"[ "OK","x",false]"#), "OK")
        XCTAssertEqual(RelayStatusBook.frameType(#"["AUTH","c"]"#), "AUTH")
        XCTAssertNil(RelayStatusBook.frameType(#"["OKAY","x"]"#))
        XCTAssertNil(RelayStatusBook.frameType(#"["EVENT","s",{"content":"\"NOTICE\""}]"#))
        XCTAssertNil(RelayStatusBook.frameType(""))
        XCTAssertNil(RelayStatusBook.frameType("[]"))
    }

    func testSignInSteps() {
        var b = book()
        let r = "wss://paid.example"
        b.dialing(r); b.opened(r, handshakeMs: 40)
        b.frame(r, #"["AUTH","challenge-1"]"#)
        XCTAssertEqual(b[r]?.signIn, .asked)
        b.frame(r, #"["AUTH","challenge-1"]"#)
        b.signedIn(r)
        XCTAssertEqual(b[r]?.signIn, .signedIn)
        XCTAssertEqual(b[r]?.log.map(\.text), ["Connected · 40 ms", "Asked to sign in", "Signed in"])
        // A sign-in belongs to its connection.
        b.closed(r, why: nil)
        XCTAssertEqual(b[r]?.signIn, .notAsked)
        b.signInRefused(r, why: "AUTH refused: restricted")
        XCTAssertEqual(b[r]?.signIn, .refused)
        XCTAssertEqual(b[r]?.signInDetail, "AUTH refused: restricted")
    }

    func testAuthRequiredCloseMeansAsked() {
        var b = book()
        b.frame("wss://p.example", #"["CLOSED","s","auth-required: sign in first"]"#)
        XCTAssertEqual(b["wss://p.example"]?.signIn, .asked)
    }

    func testRepeatsCountUpAndTheLogKeepsTheLast100() {
        var b = book()
        let r = "wss://a.example"
        b.notice(r, "slow down")
        now += 5
        b.notice(r, "slow down")
        XCTAssertEqual(b[r]?.log.count, 1)
        XCTAssertEqual(b[r]?.log.first?.repeats, 2)
        XCTAssertEqual(b[r]?.log.first?.at, now)
        for i in 0..<150 { b.notice(r, word(i)) }
        XCTAssertEqual(b[r]?.log.count, RelayStatusBook.logLines)
        XCTAssertEqual(b[r]?.log.first?.text, "Notice: \(word(50))")
        XCTAssertEqual(b[r]?.log.last?.text, "Notice: \(word(149))")
    }

    /// A different word for each n with no digits in it, so no two fold together.
    private func word(_ n: Int) -> String {
        String(String(n, radix: 26).map { c in c.isNumber ? Array("qrstuvwxyz")[Int(String(c))!] : c })
    }

    func testARelayGoingRoundTheSameLinesKeepsOneEach() {
        var b = book()
        let r = "wss://a.example"
        for i in 0..<40 {
            b.dialing(r)
            b.opened(r, handshakeMs: 100 + i)
            b.closed(r, why: "timed out")
            b.dialing(r)
            b.failed(r, why: "connection refused")
        }
        XCTAssertEqual(b[r]?.log.map(\.repeats), [40, 40, 40])
        XCTAssertEqual(b[r]?.log.map(\.text), ["Connected · 139 ms", "Dropped: timed out", "Not answering: connection refused"])
    }

    func testFoldsOnlyRecentLinesAlikeButForNumbers() {
        let t0 = Date(timeIntervalSince1970: 1), t1 = Date(timeIntervalSince1970: 2)
        var log: [RelayStatusBook.LogLine] = []
        for t in ["A", "B", "C", "D", "E", "F"] { log = RelayStatusBook.adding(t, at: t0, to: log) }
        XCTAssertEqual(RelayStatusBook.adding("A", at: t1, to: log).count, 7)
        let b = RelayStatusBook.adding("B", at: t1, to: log)
        XCTAssertEqual(b.map(\.text), ["A", "C", "D", "E", "F", "B"])
        XCTAssertEqual(b.last, RelayStatusBook.LogLine(at: t1, text: "B", repeats: 2))
        XCTAssertEqual(RelayStatusBook.adding("Closed: y", at: t1, to: [.init(at: t0, text: "Closed: x")]).count, 2)
    }

    func testLongWordsAreClippedToOneLine() {
        var b = book()
        b.notice("wss://a.example", "line one\n" + String(repeating: "x", count: 500))
        let text = b["wss://a.example"]?.log.first?.text ?? ""
        XCTAssertFalse(text.contains("\n"))
        XCTAssertTrue(text.hasSuffix("…"))
        XCTAssertEqual(text.count, "Notice: ".count + RelayStatusBook.maxText + 1)
    }

    /// Look-ups touch hundreds of relays: the oldest idle ones go, open ones stay.
    func testForgetsTheOldestIdleRelaysPastTheCap() {
        var b = book(maxRelays: 3)
        b.dialing("wss://open.example"); b.opened("wss://open.example", handshakeMs: 1)
        for i in 0..<5 {
            now += 1
            b.notice("wss://r\(i).example", "hi")
        }
        XCTAssertEqual(b.all.count, 3)
        XCTAssertNotNil(b["wss://open.example"])
        XCTAssertNotNil(b["wss://r4.example"])
        XCTAssertNotNil(b["wss://r3.example"])
    }
}
