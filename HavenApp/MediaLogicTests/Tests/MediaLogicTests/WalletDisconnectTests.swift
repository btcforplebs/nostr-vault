import XCTest
import Network
@testable import MediaLogic

/// Disconnecting a Zeus wallet link (FIPSWC) closes its port. Stubs are
/// `FipswcStubDoorTests`'; the door counts the payments that reach it.
final class WalletDisconnectTests: XCTestCase {
    private let W = String(repeating: "b", count: 64), PAY = String(repeating: "2", count: 64)
    private var door: StubDoor!
    private var node: StubNode!
    private var route: FipswcRoute!
    /// How long the reach takes.
    private var reachTakes: TimeInterval = 0

    override func setUpWithError() throws {
        door = try StubDoor(wallet: W, refuse: nil)
        node = try StubNode(door: door.port)
        route = FipswcRoute(patience: 2) { [unowned self] _ in
            Thread.sleep(forTimeInterval: self.reachTakes)
            return (.ready, self.node.grant())
        }
    }

    // MARK: - The port

    func testDisconnectingClosesThePort() throws {
        let url = try route.socketURL(for: link())
        try pay(url)
        let proxy = try XCTUnwrap(route.peekForTests(link()))
        let start = Date()
        route.release(link())
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1, "called on the main thread")
        XCTAssertNil(route.peekForTests(link()))
        let end = Date().addingTimeInterval(3)
        while proxy.answers(), Date() < end { usleep(5_000) }
        XCTAssertFalse(proxy.answers())
        XCTAssertThrowsError(try pay(url))
        XCTAssertEqual(paid, 1)
    }

    /// Disconnected while a payment is still reaching Zeus: no port for it.
    func testAPaymentStillReachingZeusGetsNoPort() {
        reachTakes = 0.5
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [route] in route!.release(self.link()) }
        XCTAssertThrowsError(try route.socketURL(for: link()))
        XCTAssertNil(route.peekForTests(link()))
        XCTAssertTrue(node.tokens.isEmpty)
    }

    /// A payment sent before the disconnect still hears its answer.
    func testAPaymentAlreadySentStillGetsItsAnswer() throws {
        let sent = open(try route.socketURL(for: link()))
        defer { sent.cancel(with: .goingAway, reason: nil) }
        try send(sent)
        let proxy = try XCTUnwrap(route.peekForTests(link()))
        route.release(link())
        let end = Date().addingTimeInterval(3)
        while proxy.isOpen, Date() < end { usleep(5_000) }
        XCTAssertFalse(proxy.isOpen)
        try send(sent)
    }

    func testConnectingAgainAtOnceWorksButTheOldRequestStaysOff() throws {
        let old = try route.socketURL(for: link())
        reachTakes = 0.5
        var late: Result<URL, Error>?
        let done = expectation(description: "old request over")
        DispatchQueue.global().async { [route] in
            late = Result { try route!.socketURL(for: self.link()) }
            done.fulfill()
        }
        usleep(200_000)
        route.release(link())
        let new = try route.socketURL(for: link())
        wait(for: [done], timeout: 5)
        XCTAssertThrowsError(try XCTUnwrap(late).get())
        XCTAssertNotEqual(new.path, old.path)
        try pay(new)
        XCTAssertThrowsError(try pay(old))
        XCTAssertEqual(paid, 1)
    }

    /// A new connection to the same Zeus replaces the old one, tested before it is saved.
    func testReplacingALinkClosesOnlyTheOldOne() throws {
        let new = link(secret: "c")
        let oldURL = try route.socketURL(for: link()), newURL = try route.socketURL(for: new)
        XCTAssertNotEqual(oldURL, newURL, "two links never share a port")
        route.release(link())
        XCTAssertEqual(try route.socketURL(for: new), newURL)
        try pay(newURL)
        XCTAssertThrowsError(try pay(oldURL))
    }

    // MARK: - The connect test

    /// As `WalletNWCConnectView.connectTapped`: the port opened by a test that failed.
    func testAFailedConnectTestClosesItsPortAndTryingAgainWorks() throws {
        route.testBegan(link())
        let old = try route.socketURL(for: link())
        let proxy = try XCTUnwrap(route.peekForTests(link()))
        route.testEnded(link(), saved: nil)
        XCTAssertNil(route.peekForTests(link()))
        route.testBegan(link())
        let new = try route.socketURL(for: link())
        XCTAssertNotEqual(new, old)
        try pay(new)
        route.testEnded(link(), saved: link())
        XCTAssertEqual(try route.socketURL(for: link()), new, "kept, so its port stays")
        let end = Date().addingTimeInterval(3)
        while proxy.answers(), Date() < end { usleep(5_000) }
        XCTAssertFalse(proxy.answers())
        XCTAssertThrowsError(try pay(old))
    }

    func testAFailedConnectTestLeavesTheConnectedWalletAlone() throws {
        let mine = try route.socketURL(for: link()), other = link(secret: "c")
        // Another link fails, then the connected one's own link does.
        for tested in [other, link()] {
            route.testBegan(tested)
            _ = try route.socketURL(for: tested)
            route.testEnded(tested, saved: link())
        }
        XCTAssertNil(route.peekForTests(other))
        XCTAssertEqual(try route.socketURL(for: link()), mine)
        try pay(mine)
    }

    /// The screen was closed and opened again: the first test ends during the second.
    func testAnEarlierTestEndingDoesNotStopTheOneRunning() throws {
        route.testBegan(link())
        _ = try route.socketURL(for: link())
        route.testBegan(link())
        reachTakes = 0.5
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [route] in route!.testEnded(self.link(), saved: nil) }
        try pay(try route.socketURL(for: link()))
        route.testEnded(link(), saved: nil)
        XCTAssertNil(route.peekForTests(link()))
    }

    func testTheConnectScreenEndsEveryTestAfterSaving() throws {
        let tap = try AppSource.part(of: "Views/Wallet/WalletNWCConnectView.swift", from: "NWCService.connectTestBegan(uri)", to: "testing = false")
        let end = try XCTUnwrap(tap.range(of: "NWCService.connectTestEnded(uri)"))
        XCTAssertTrue(tap[end.upperBound...].allSatisfy(\.isWhitespace), "after every way out")
        XCTAssertFalse(tap.contains("return"))
        XCTAssertEqual(tap[..<end.lowerBound].components(separatedBy: "wallet.connectNWC(uri)").count, 3)
    }

    // MARK: - The payment

    func testAPaymentAfterADisconnect() {
        XCTAssertEqual(NWCLinkTurn.onConnected(linkGone: false, requestSent: false), .send)
        XCTAssertEqual(NWCLinkTurn.onConnected(linkGone: false, requestSent: true), .send, "back from Zeus, as before")
        XCTAssertEqual(NWCLinkTurn.onConnected(linkGone: true, requestSent: false), .endNotSent)
        XCTAssertEqual(NWCLinkTurn.onConnected(linkGone: true, requestSent: true), .endMayStillPay)
    }

    func testWhatCountsAsTheLinkGoingAway() {
        let a = uri(), b = uri(secret: "c"), relay = "nostr+walletconnect://\(W)?relay=wss://r&secret=x"
        for (old, new, gone) in [("", a, false), (a, a, false), (a, " \(a)\n", false), (a, a + "&name=Zeus", false),
                                 (a, b, true), (a, "", true), (a, relay, true), (relay, "", true), (relay, relay, false)] {
            var turn = NWCLinkTurn()
            let before = turn
            XCTAssertEqual(turn.saved(old: old, new: new), gone, "\(old) -> \(new)")
            XCTAssertEqual(turn != before, gone)
        }
        // Disconnected and connected again: still not the link it started with.
        var turn = NWCLinkTurn()
        let start = turn
        _ = turn.saved(old: a, new: "")
        _ = turn.saved(old: "", new: a)
        XCTAssertNotEqual(turn, start)
    }

    // MARK: - Wiring (these can't be built here)

    func testPayInvoiceChecksTheLinkBeforeEverySend() throws {
        let pay = "Services/NWC/NWCService+PayInvoice.swift"
        let start = try AppSource.part(of: pay, from: "let nwcURI = ", to: "parseURI")
        XCTAssertTrue(start.contains("let turn = linkTurn"))
        XCTAssertTrue(start.contains("started?.holdsLink(turn: turn, linked: !nwcURI.isEmpty) ?? true else { throw NWCError.walletDisconnected }"))
        XCTAssertFalse(start.contains("await"), "the link and its turn are read together")
        let up = try AppSource.part(of: pay, from: "if state == .connected {", to: "wsClient.send(text: subStr)")
        XCTAssertTrue(up.contains("NWCLinkTurn.onConnected(linkGone: linkGone(), requestSent: requestSent) == .send else {"))
        XCTAssertTrue(up.contains("complete(.failure(noAnswer()))"))
        XCTAssertEqual(try AppSource.read(pay).components(separatedBy: "wsClient.send(").count, 3, "one place sends")
        let ends = try AppSource.part(of: pay, from: "let noAnswer: () -> Error = {", to: "let started")
        XCTAssertTrue(ends.contains("if !requestSent && linkGone() { return NWCError.walletDisconnected }"))
        let back = try AppSource.part(of: pay, from: "ZeusWake.shared.register(wakeId)", to: "wsClient.connect")
        XCTAssertTrue(back.contains("!linkGone()"))
        let settles = try AppSource.part(of: "Services/NWCService.swift", from: "var mayStillSettle", to: "return true")
        XCTAssertFalse(settles.contains("walletDisconnected"), "not sent, so it can be paid again")
        XCTAssertTrue(settles.contains(".sentNoReply"))
    }

    func testEveryPlaceThatChangesTheLinkSaysSo() throws {
        let wallet = try AppSource.read("Services/WalletState.swift")
        XCTAssertEqual(wallet.components(separatedBy: "config.config.nwcURI = ").count, 3)
        XCTAssertEqual(wallet.components(separatedBy: "NWCService.walletLinkSaved(old: old, new: ").count, 3)
        let config = "Services/ConfigService.swift"
        XCTAssertTrue(try AppSource.part(of: config, from: "func resetApp()", to: "forgetAll()")
            .contains("NWCService.walletLinkSaved(old: oldWallet, new: \"\")"))
        XCTAssertTrue(try AppSource.part(of: config, from: "func reload()", to: "savedHasKey")
            .contains("NWCService.walletLinkSaved(old: oldWallet, new: config.nwcURI)"))
        // The link is shared by the device's accounts: removing one keeps it.
        for file in ["Services/ConfigService+RemoveAccount.swift", "Models/Config/HavenConfig+RemoveAccount.swift"] {
            let text = try AppSource.read(file)
            XCTAssertFalse(text.contains("nwcURI") || text.contains("walletLinkSaved"), file)
        }
    }

    // MARK: - Helpers

    private func uri(secret: Character = "7") -> String {
        "nostr+fipswc://\(W)?fips=npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d&fips_port=4847&secret=\(String(repeating: secret, count: 64))"
    }
    private func link(secret: Character = "7") -> FipswcLink { FipswcLink.parse(uri(secret: secret))! }

    private var paid: Int { door.received.filter { $0.first as? String == "EVENT" }.count }

    private func open(_ url: URL) -> URLSessionWebSocketTask {
        let t = URLSession.shared.webSocketTask(with: url)
        t.resume()
        return t
    }

    private func pay(_ url: URL) throws {
        let t = open(url)
        defer { t.cancel(with: .goingAway, reason: nil) }
        try send(t)
    }

    /// Sends the payment and waits for the wallet's reply.
    private func send(_ task: URLSessionWebSocketTask) throws {
        let ev: [Any] = ["EVENT", ["id": PAY, "pubkey": String(repeating: "1", count: 64), "kind": 23194]]
        task.send(.string(String(decoding: try JSONSerialization.data(withJSONObject: ev), as: UTF8.self))) { _ in }
        while true {
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var got: Result<URLSessionWebSocketTask.Message, Error> = .failure(URLError(.timedOut))
            task.receive { got = $0; done.signal() }
            _ = done.wait(timeout: .now() + 5)
            if case .string(let s) = try got.get(), s.hasPrefix("[\"EVENT\"") { return }
        }
    }
}
