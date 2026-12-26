import XCTest
import Network
@testable import MediaLogic

/// The Zeus wallet link's loopback port after iOS closed it behind the app's
/// back, as `SignerPortKeeperTests` does for the signer. Stubs are
/// `FipswcStubDoorTests`'. A payment is one signed EVENT, and the door counts
/// how many reach it.
final class FipswcPortTests: XCTestCase {
    private let W = "b889ff5b1513b641e2a139f661a661364979c5beee91842f8f0ef42ab558e9d4"
    private let PAY = String(repeating: "2", count: 64), NEXT = String(repeating: "4", count: 64)
    private var link: FipswcLink!
    private var door: StubDoor!
    private var node: StubNode!
    private var route: FipswcRoute!
    private let lock = NSLock()
    private var logged: [String] = []

    override func setUpWithError() throws {
        link = try XCTUnwrap(FipswcLink.parse("nostr+fipswc://\(W)?fips=npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d&fips_port=4847&secret=71a8c14c1407c113601079c4302dab36460f0ccd0ad506f1f2dc73b5100e4f3c"))
        door = try StubDoor(wallet: W, refuse: nil)
        node = try StubNode(door: door.port)
        route = FipswcRoute(patience: 2, log: { [weak self] l in
            guard let self else { return }
            self.lock.lock(); self.logged.append(l); self.lock.unlock()
        }) { [node] _ in (.ready, node!.grant()) }
    }

    override func tearDown() { route.releaseAll() }

    func testADeadPortIsReplacedBeforeTheNextRequest() throws {
        let old = try route.socketURL(for: link)
        try pay(old, PAY)
        try killPort()
        XCTAssertThrowsError(try pay(old, NEXT), "the port must really be dead")

        let new = try route.socketURL(for: link)
        try pay(new, NEXT)
        XCTAssertEqual(paid, [PAY, NEXT])
        XCTAssertEqual(logged, ["NWC: wallet port dead; opening a new one"])
        XCTAssertEqual(try route.socketURL(for: link), new, "a working port is kept")
    }

    /// A payment went out, the phone was locked, the port died and another
    /// request opened a new one. The payment's re-send on return
    /// (`ZeusWakeRules.resendsOnReturn`) dials the URL it has: it must fail,
    /// so the wait ends as "may still pay", as it did before.
    func testAPaymentInFlightNeverGoesOutAgainOnTheNewPort() throws {
        let old = try route.socketURL(for: link)
        try pay(old, PAY)
        try killPort()
        let new = try route.socketURL(for: link)
        XCTAssertNotEqual(new.path, old.path, "a new token")

        XCTAssertThrowsError(try pay(old, PAY))
        // Even if the new port had been given the old number.
        var same = try XCTUnwrap(URLComponents(url: new, resolvingAgainstBaseURL: false))
        same.path = old.path
        XCTAssertThrowsError(try pay(try XCTUnwrap(same.url), PAY))
        XCTAssertEqual(paid, [PAY])
    }

    /// A payment still waiting on a connection that outlived the port keeps it.
    func testAnOpenConnectionSurvivesTheNewPort() throws {
        let waiting = open(try route.socketURL(for: link))
        defer { waiting.cancel(with: .goingAway, reason: nil) }
        try send(waiting, PAY)
        try killPort()
        _ = try route.socketURL(for: link)
        try send(waiting, NEXT)
        XCTAssertEqual(paid, [PAY, NEXT])
        // The wallet is disconnected: that connection ends too.
        route.release(wallet: W)
        XCTAssertThrowsError(try send(waiting, PAY))
    }

    func testASlowPortIsKeptAndASilentOneReplaced() throws {
        let old = try route.socketURL(for: link)
        try stall(1)
        XCTAssertEqual(try route.socketURL(for: link), old)
        XCTAssertEqual(logged, [])
        try stall(3)
        let new = try route.socketURL(for: link)
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(logged, ["NWC: wallet port silent for 2 s; opening a new one"])
        try pay(new, PAY)
        XCTAssertThrowsError(try pay(old, PAY))
        XCTAssertEqual(paid, [PAY])
    }

    func testRequestsAtOnceShareOneNewPort() throws {
        _ = try route.socketURL(for: link)
        try killPort()
        var urls: [URL] = []
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            let u = try? route.socketURL(for: link)
            lock.lock(); if let u { urls.append(u) }; lock.unlock()
        }
        XCTAssertEqual(urls.count, 4)
        XCTAssertEqual(Set(urls).count, 1)
        XCTAssertEqual(logged.count, 1)
    }

    /// The wallet is disconnected while its port is tested: nothing is opened.
    func testADisconnectedWalletGetsNoNewPort() throws {
        _ = try route.socketURL(for: link)
        try stall(1.5)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { [route, W] in route!.release(wallet: W) }
        XCTAssertThrowsError(try route.socketURL(for: link))
        XCTAssertNil(route.peekForTests(W))
    }

    // MARK: - Helpers

    /// The payments the door got, by request id.
    private var paid: [String] {
        door.received.filter { $0.first as? String == "EVENT" }.compactMap { ($0[1] as? [String: Any])?["id"] as? String }
    }

    private func open(_ url: URL) -> URLSessionWebSocketTask {
        let t = URLSession.shared.webSocketTask(with: url)
        t.resume()
        return t
    }

    private func pay(_ url: URL, _ id: String) throws {
        let t = open(url)
        defer { t.cancel(with: .goingAway, reason: nil) }
        try send(t, id)
    }

    /// Sends the EVENT and waits for the wallet's reply to it.
    private func send(_ task: URLSessionWebSocketTask, _ id: String) throws {
        let ev: [Any] = ["EVENT", ["id": id, "pubkey": String(repeating: "1", count: 64), "kind": 23194]]
        task.send(.string(String(decoding: try JSONSerialization.data(withJSONObject: ev), as: UTF8.self))) { _ in }
        while true {
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var got: Result<URLSessionWebSocketTask.Message, Error> = .failure(URLError(.timedOut))
            task.receive { got = $0; done.signal() }
            _ = done.wait(timeout: .now() + 5)
            if case .string(let s) = try got.get(), s.hasPrefix("[\"EVENT\""), s.contains(id) { return }
        }
    }

    /// What iOS does to a suspended app: the port is gone, the proxy isn't told.
    private func killPort() throws {
        let proxy = try XCTUnwrap(route.peekForTests(W))
        try XCTUnwrap(proxy.listenerForTests).cancel()
        let end = Date().addingTimeInterval(5)
        while proxy.answers(), Date() < end { usleep(10_000) }
        XCTAssertFalse(proxy.answers())
    }

    /// The proxy sees nothing for `seconds`.
    private func stall(_ seconds: TimeInterval) throws {
        let began = DispatchSemaphore(value: 0)
        try XCTUnwrap(route.peekForTests(W)).queue.async { began.signal(); Thread.sleep(forTimeInterval: seconds) }
        began.wait()
    }
}
