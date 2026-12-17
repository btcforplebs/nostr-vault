import Combine
import XCTest
@testable import MediaLogic

/// Memory hunt 2026-12-17: a 55-minute sim run grew ~210 URLSessions an hour
/// (`__NSURLSessionLocal`) while live `WebSocketClient`s stayed at 18-21.
/// Each client made a session per dial, and the system keeps an opened,
/// cancelled WebSocket task (and so its session) alive even after
/// `invalidateAndCancel()` completes: measured here, 10 of 10 sessions of
/// dropped clients were still alive. Every client now dials through one
/// shared session (`WebSocketSessionRouter`).
final class WebSocketClientSessionLeakTests: XCTestCase {
    private var server: SlowCloseServer!

    override func setUpWithError() throws {
        server = try SlowCloseServer(closeReplyDelay: 0)
    }

    override func tearDown() {
        server.stop()
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 5, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(cond(), "timed out waiting for \(what)")
    }

    private final class Weak { weak var value: AnyObject?; init(_ v: AnyObject?) { value = v } }

    /// Clients that connect, disconnect and are dropped, as temporary fetch
    /// sockets are: no new session, the clients are freed, and the router
    /// forgets every socket.
    func testDroppedClientsLeaveNoSessionOrOwnerBehind() {
        let router = WebSocketSessionRouter.shared
        let shared = router.sessionForTests
        let baseline = router.openTaskCount
        var clients: [Weak] = []
        for i in 0..<10 {
            autoreleasepool {
                let client = WebSocketClient()
                client.connect(url: server.url)
                waitFor("open \(i)") { client.connectionState == .connected }
                clients.append(Weak(client))
                client.disconnect()
            }
        }
        XCTAssertEqual(server.accepted, 10)
        XCTAssertTrue(router.sessionForTests === shared, "a dial made a new session")
        waitFor("clients freed") { clients.allSatisfy { $0.value == nil } }
        waitFor("router forgot the sockets") { router.openTaskCount <= baseline }
        XCTAssertEqual(router.openTaskCount, baseline)
    }

    /// A long-lived client that reconnects keeps no earlier socket's owner.
    func testReconnectsLeaveNoOwnerBehind() {
        let router = WebSocketSessionRouter.shared
        let baseline = router.openTaskCount
        let client = WebSocketClient()
        for i in 0..<10 {
            client.connect(url: server.url)
            waitFor("open \(i)") { server.accepted == i + 1 && client.connectionState == .connected }
        }
        waitFor("replaced sockets forgotten") { router.openTaskCount <= baseline + 1 }
        XCTAssertEqual(router.openTaskCount, baseline + 1, "only the socket in use is routed")
        client.disconnect()
        waitFor("last socket forgotten") { router.openTaskCount <= baseline }
    }

    /// One session now carries every socket: many to one host must all open
    /// (this device's relay takes most of them).
    func testManySocketsToOneHostAllOpen() {
        let clients = (0..<16).map { _ in WebSocketClient() }
        clients.forEach { $0.connect(url: server.url) }
        waitFor("all 16 open", timeout: 8) { clients.allSatisfy { $0.connectionState == .connected } }
        XCTAssertEqual(server.accepted, 16)
        clients.forEach { $0.disconnect() }
    }

    /// Events still reach the right client: a relay close on one socket
    /// marks only that client.
    func testCallbacksReachTheirOwnClient() {
        let a = WebSocketClient(), b = WebSocketClient()
        a.connect(url: server.url)
        b.connect(url: server.url)
        waitFor("both open") { a.connectionState == .connected && b.connectionState == .connected }
        a.disconnect()
        waitFor("a closed") { a.connectionState == .disconnected }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(b.connectionState, .connected)
        b.disconnect()
    }
}

/// A client with no other owner lives while its socket is open, as it did
/// when its own session held it as the delegate.
final class WebSocketClientLifetimeTests: XCTestCase {
    func testAnUnownedClientLivesUntilItsSocketEnds() throws {
        let server = try SlowCloseServer(closeReplyDelay: 0)
        defer { server.stop() }
        final class Weak { weak var value: WebSocketClient? }
        let weak = Weak()
        // Held until it dialled (connect's own block takes it weakly, then
        // and now), then let go: only the socket keeps it.
        autoreleasepool {
            let client = WebSocketClient()
            weak.value = client
            client.connect(url: server.url)
            let end = Date().addingTimeInterval(5)
            while client.connectionState != .connected && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(weak.value?.connectionState, .connected, "the client went away with its socket open")
        weak.value?.disconnect()
        let gone = Date().addingTimeInterval(5)
        while weak.value != nil && Date() < gone { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertNil(weak.value, "disconnected, the client is freed")
    }
}
