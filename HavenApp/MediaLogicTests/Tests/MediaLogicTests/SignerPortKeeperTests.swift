import XCTest
import Network
@testable import MediaLogic

/// The signer's loopback port after iOS closed it behind the app's back
/// (RESEARCH/NV_SIGNER_LOST_AFTER_LOCK 2026-12-22). A test closes the
/// listener without telling the proxy; the stub node and door are
/// `FipswcStubDoorTests`'.
final class SignerPortKeeperTests: XCTestCase {
    private let signer = String(repeating: "a", count: 64)
    private var door: StubDoor!
    private var node: StubNode!
    private var keeper: SignerPortKeeper!
    private let moved = Lines(), log = Lines()

    override func setUpWithError() throws {
        door = try StubDoor(wallet: signer, refuse: nil)
        node = try StubNode(door: door.port)
        keeper = SignerPortKeeper(onMoved: { [moved] in moved.add($0) }, log: { [log] in log.add($0) })
    }

    override func tearDown() { keeper.release(signer) }

    // MARK: - A dead port

    func testADeadPortIsReopenedOnTheSameURL() throws {
        let first = try url()
        XCTAssertTrue(first.changed)
        try ask(first.ws)
        try killPort()
        XCTAssertThrowsError(try ask(first.ws), "the port must really be dead")

        XCTAssertEqual(keeper.reviveAll(), [])
        // Go still dials the old URL: that one has to work.
        try ask(first.ws)
        let again = try url()
        XCTAssertEqual(again.ws, first.ws)
        XCTAssertFalse(again.changed, "the live session is kept: no new login")
        XCTAssertEqual(moved.all, [])
        XCTAssertEqual(log.all, ["NIP-46: signer port dead, reopened", "NIP-46: signer port OK"])
    }

    func testADeadPortIsReopenedBeforeItsURLIsGivenOutAgain() throws {
        let first = try url()
        try killPort()
        let again = try url()
        XCTAssertEqual(again.ws, first.ws)
        XCTAssertFalse(again.changed)
        try ask(again.ws)
    }

    /// Go's old connection can outlive the listener on the same number.
    func testAnOldConnectionDoesNotStopTheReopening() throws {
        let ws = try url().ws
        let old = try Socket(ws)
        defer { old.close() }
        try old.ask()
        try killPort()
        XCTAssertEqual(keeper.reviveAll(), [])
        XCTAssertEqual(try url().ws, ws)
        try ask(ws)
        try old.ask()
    }

    func testAReopenedPortIsStillLocalAndStillWantsTheToken() throws {
        let ws = try url().ws
        try killPort()
        _ = keeper.reviveAll()
        let params = try XCTUnwrap(keeper.peekForTests(signer)?.listenerForTests).parameters
        guard case .hostPort(let host, _)? = params.requiredLocalEndpoint else { return XCTFail("any address") }
        XCTAssertEqual(host, "127.0.0.1")
        let asked = node.tokens.count
        var parts = try XCTUnwrap(URLComponents(string: ws))
        parts.path = "/" + String(repeating: "0", count: 32)
        XCTAssertThrowsError(try ask(try XCTUnwrap(parts.string)))
        XCTAssertEqual(node.tokens.count, asked)
    }

    // MARK: - A healthy port

    func testAHealthyPortAndItsOpenConnectionAreLeftAlone() throws {
        let ws = try url().ws
        let socket = try Socket(ws)
        defer { socket.close() }
        try socket.ask()
        let before = try XCTUnwrap(keeper.peekForTests(signer)?.listenerForTests)
        XCTAssertEqual(keeper.reviveAll(), [])
        XCTAssertTrue(keeper.peekForTests(signer)?.listenerForTests === before)
        try socket.ask()
        XCTAssertEqual(node.tokens.count, 1, "the check opens no stream to the signer")
        XCTAssertEqual(log.all, ["NIP-46: signer port OK"])
    }

    // MARK: - A slow phone

    /// The app is slow to see the call, but the port is fine: nothing closes,
    /// and the request already waiting on it gets its answer.
    func testASlowPortIsKeptWithTheRequestWaitingOnIt() throws {
        let ws = try url().ws
        let before = try XCTUnwrap(keeper.peekForTests(signer)?.listenerForTests)
        try stall(3)
        let waiting = Waiting(ws)
        XCTAssertEqual(keeper.reviveAll(), [])
        XCTAssertNil(waiting.failure())
        XCTAssertTrue(keeper.peekForTests(signer)?.listenerForTests === before)
        XCTAssertEqual(log.all, ["NIP-46: signer port slow, kept"])
        XCTAssertFalse(try url().changed)
        XCTAssertEqual(moved.all, [])
    }

    func testAPortSilentPastTheLimitMovesWithOneLogin() throws {
        let first = try url()
        try stall(7)
        XCTAssertEqual(keeper.reviveAll(), [signer])
        XCTAssertEqual(log.all, ["NIP-46: signer port silent for 4 s; moved to a new one, logging in again"])
        let again = try url()
        XCTAssertNotEqual(again.ws, first.ws)
        XCTAssertTrue(again.changed)
        XCTAssertFalse(try url().changed)
        XCTAssertEqual(moved.all, [signer])
        try ask(again.ws)
    }

    func testTheAppWaitsTenSeconds() {
        XCTAssertEqual(FipsNodeStreamProxy { nil }.patience, 10)
    }

    // MARK: - The number was taken

    func testATakenPortMovesToANewOneAndForcesALogin() throws {
        let first = try url()
        try killPort()
        let other = try TakenPort(try port(of: first.ws))

        XCTAssertEqual(keeper.reviveAll(), [signer])
        XCTAssertEqual(moved.all, [signer], "the old Go session is closed")
        XCTAssertEqual(log.all, ["NIP-46: signer port silent for 4 s; moved to a new one, logging in again"], "not \"dead\": it wasn't refused")
        let again = try url()
        XCTAssertNotEqual(try port(of: again.ws), try port(of: first.ws))
        XCTAssertNotEqual(URL(string: again.ws)?.path, URL(string: first.ws)?.path, "a new token too")
        XCTAssertTrue(again.changed, "the next connect must log in")
        try ask(again.ws)
        XCTAssertFalse(try url().changed, "once only")
        // Whoever has the number now was told nothing by the check.
        XCTAssertEqual(other.bytesReceived(), 0)
    }

    func testATakenPortIsAlsoFoundWhenConnecting() throws {
        let first = try url()
        try killPort()
        let other = try TakenPort(try port(of: first.ws))
        let again = try url()
        XCTAssertNotEqual(again.ws, first.ws)
        XCTAssertTrue(again.changed)
        XCTAssertEqual(moved.all, [signer])
        try ask(again.ws)
        _ = other
    }

    // MARK: - Races

    func testQuickReturnsReopenThePortOnce() throws {
        let ws = try url().ws
        for _ in 0..<5 {
            try killPort()
            log.clear()
            DispatchQueue.concurrentPerform(iterations: 4) { _ in _ = keeper.reviveAll() }
            XCTAssertEqual(log.all.sorted(), Array(repeating: "NIP-46: signer port OK", count: 3) + ["NIP-46: signer port dead, reopened"])
            try ask(ws)
        }
        XCTAssertEqual(moved.all, [])
    }

    func testAReleasedPortIsNeverReopened() throws {
        let ws = try url().ws
        let proxy = try XCTUnwrap(keeper.peekForTests(signer))
        keeper.release(signer)
        XCTAssertTrue(keeper.isEmpty)
        // A check that was already under way when the session was dropped.
        XCTAssertEqual(proxy.revive(), .lost)
        XCTAssertFalse(proxy.isOpen)
        XCTAssertEqual(keeper.reviveAll(), [])
        XCTAssertThrowsError(try ask(ws))
    }

    /// Sign-out while a check waits on a slow port: the check ends at once, so
    /// a new sign-in isn't held up, and nothing is moved or logged as dead.
    func testSignOutEndsACheckThatIsWaiting() throws {
        _ = try url()
        try stall(3)
        let done = expectation(description: "check over")
        Thread.detachNewThread { [keeper] in
            XCTAssertEqual(keeper?.reviveAll(), [])
            done.fulfill()
        }
        usleep(500_000)
        keeper.release(signer)
        wait(for: [done], timeout: 1.5)
        XCTAssertTrue(keeper.isEmpty)
        XCTAssertEqual(moved.all, [])
        XCTAssertEqual(log.all, [])
    }

    /// Stop ends all three: the listener, a check under way and every open
    /// connection.
    func testStopEndsThePortTheCheckAndOpenConnections() throws {
        let ws = try url().ws
        let proxy = try XCTUnwrap(keeper.peekForTests(signer))
        let open = [try Socket(ws), try Socket(ws)]
        defer { open.forEach { $0.close() } }
        for s in open { try s.ask() }
        try stall(2)
        let done = expectation(description: "check over")
        Thread.detachNewThread { _ = proxy.revive(); done.fulfill() }
        usleep(300_000)
        proxy.stop()
        wait(for: [done], timeout: 1)
        XCTAssertFalse(proxy.isOpen)
        let start = Date()
        for s in open { XCTAssertThrowsError(try s.ask()) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "ended, not just silent")
        XCTAssertFalse(TakenPort.accepts(proxy.port))
    }

    // MARK: - Where it is called (NIP46Service can't be built here)

    func testTheReturnToTheFrontChecksThePortBeforeAnythingElse() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Services/NIP46Service.swift")
        let text = try String(contentsOf: app, encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "func resumeAfterForeground() {"))
        let end = try XCTUnwrap(text.range(of: "private func resumeSession() {", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]
        XCTAssertTrue(body.contains("Task.detached(priority: .userInitiated) { FipsNodeSignerRoute.reviveAll() }.value"))
        XCTAssertFalse(body.contains("outstandingRequests"), "requests in flight must not stop the check")
        XCTAssertTrue(text[end.upperBound...].contains("guard outstandingRequests == 0 else { return }"))
    }

    // MARK: - Helpers

    private func url() throws -> (ws: String, changed: Bool) {
        try XCTUnwrap(keeper.url(for: signer) { [node] in FipsNodeStreamProxy(patience: 4) { node?.grant() } })
    }

    private func port(of ws: String) throws -> UInt16 { UInt16(try XCTUnwrap(URL(string: ws)?.port)) }

    /// What iOS does to a suspended app: the port is gone, the proxy isn't told.
    private func killPort() throws {
        let proxy = try XCTUnwrap(keeper.peekForTests(signer))
        let l = try XCTUnwrap(proxy.listenerForTests)
        l.cancel()
        let end = Date().addingTimeInterval(5)
        while TakenPort.accepts(proxy.port), Date() < end { usleep(10_000) }
        XCTAssertFalse(TakenPort.accepts(proxy.port))
    }

    /// The proxy sees nothing for `seconds`, as on a phone with no time for it.
    private func stall(_ seconds: TimeInterval) throws {
        let began = DispatchSemaphore(value: 0)
        try XCTUnwrap(keeper.peekForTests(signer)).queue.async { began.signal(); Thread.sleep(forTimeInterval: seconds) }
        began.wait()
    }

    private func ask(_ ws: String) throws {
        let s = try Socket(ws)
        defer { s.close() }
        try s.ask()
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    func clear() { lock.lock(); lines = []; lock.unlock() }
}

/// Go's side: a WebSocket to the URL it was given. `ask` is one REQ and its EOSE.
private final class Socket {
    private let task: URLSessionWebSocketTask
    init(_ ws: String) throws {
        task = URLSession.shared.webSocketTask(with: try XCTUnwrap(URL(string: ws)))
        task.resume()
    }
    func close() { task.cancel(with: .goingAway, reason: nil) }
    func ask() throws {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<URLSessionWebSocketTask.Message, Error> = .failure(URLError(.timedOut))
        task.send(.string(#"["REQ","s",{}]"#)) { _ in }
        task.receive { result = $0; done.signal() }
        _ = done.wait(timeout: .now() + 10)
        guard case .string(let s) = try result.get(), s.contains("EOSE") else { throw URLError(.badServerResponse) }
    }
}

/// A request already on its way.
private final class Waiting: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var error: Error?
    init(_ ws: String) {
        let sent = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            do {
                let s = try Socket(ws)
                sent.signal()
                defer { s.close() }
                try s.ask()
            } catch { self.error = error }
            done.signal()
        }
        sent.wait()
        usleep(300_000) // its call reaches the port
    }
    func failure() -> Error? { done.wait(timeout: .now() + 12) == .success ? error : URLError(.timedOut) }
}

/// Another app's plain listener on a port number.
private final class TakenPort {
    private let fd: Int32
    init(_ port: UInt16) throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        let bound = Self.at(port) { bind(fd, $0, $1) }
        guard bound == 0, listen(fd, 16) == 0 else { throw URLError(.cannotConnectToHost) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    }
    deinit { close(fd) }

    func bytesReceived() -> Int {
        var total = 0
        while case let c = accept(fd, nil, nil), c >= 0 {
            _ = fcntl(c, F_SETFL, O_NONBLOCK)
            var b = [UInt8](repeating: 0, count: 256)
            total += max(0, read(c, &b, b.count))
            close(c)
        }
        return total
    }

    static func accepts(_ port: UInt16) -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(s) }
        return at(port) { connect(s, $0, $1) } == 0
    }

    private static func at(_ port: UInt16, _ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
}
