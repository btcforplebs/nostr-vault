import XCTest
import Network
@testable import MediaLogic

/// FIPSWC end to end on 127.0.0.1, with no FIPS Node and no Zeus: a stub node
/// (the `stream` grant's local port: `token\n` in, `proof\n` out, then the
/// bytes go on) spliced to a stub door (a WebSocket that answers like Zeus's
/// `FipsDoorPool`). The client side is the app's: `FipswcRoute` +
/// `FipsNodeStreamProxy` + `FipswcWire`.
final class FipswcStubDoorTests: XCTestCase {
    let W = "b889ff5b1513b641e2a139f661a661364979c5beee91842f8f0ef42ab558e9d4"
    let S = "71a8c14c1407c113601079c4302dab36460f0ccd0ad506f1f2dc73b5100e4f3c"
    let NPUB = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"
    let C = "1111111111111111111111111111111111111111111111111111111111111111"
    let ID = "2222222222222222222222222222222222222222222222222222222222222222"

    private var link: FipswcLink {
        FipswcLink.parse("nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)")!
    }

    /// The whole exchange: REQ then EVENT on one socket, OK, then the reply.
    func testRequestReachesDoorAndReplyComesBack() throws {
        let door = try StubDoor(wallet: W, refuse: nil)
        let node = try StubNode(door: door.port)
        var reaches: [FipswcLink] = []
        let route = FipswcRoute { l in
            reaches.append(l)
            return (.ready, node.grant())
        }
        let url = try route.socketURL(for: link)
        // Only ever a loopback socket: never a relay.
        XCTAssertEqual(url.scheme, "ws")
        XCTAssertEqual(url.host, "127.0.0.1")
        XCTAssertEqual(reaches.map(\.fipsNode), [NPUB])
        XCTAssertEqual(reaches.map(\.fipsPort), [4847])

        let frames = try exchange(url)
        XCTAssertEqual(door.received.map { $0.first as? String }, ["REQ", "EVENT"], "REQ before EVENT on one socket")
        let req = door.received[0]
        XCTAssertEqual((req[2] as? [String: Any])?["#p"] as? [String], [C])
        let ev = door.received[1][1] as? [String: Any]
        XCTAssertEqual(ev?["tags"] as? [[String]], [["p", W], ["encryption", "nip44_v2"]])
        // The door got the request line with the proxy's token taken off.
        XCTAssertEqual(node.requestLines, ["GET / HTTP/1.1"])
        // The node got the grant's token and nothing else first.
        XCTAssertEqual(node.tokens, [node.token])

        let kinds = frames.map { FipswcWire.classify($0, requestId: ID, subId: "sub") }
        XCTAssertTrue(kinds.contains(.accepted))
        XCTAssertTrue(kinds.contains(.event))
        let reply = try XCTUnwrap(frames.first { $0.first as? String == "EVENT" })
        let replyEvent = try XCTUnwrap(reply[2] as? [String: Any])
        XCTAssertTrue(NWCReply.isReply(replyEvent, walletPubkey: W, requestId: ID, sigValid: { _ in true }))

        // The same route URL again (a re-send after waking Zeus) asks for a new stream.
        let again = try route.socketURL(for: link)
        XCTAssertEqual(again, url)
        _ = try exchange(again)
        XCTAssertEqual(node.tokens.count, 2)
    }

    /// The door turns away an unknown connection key: the app reads "revoked".
    func testUnknownConnectionIsRevoked() throws {
        let door = try StubDoor(wallet: W, refuse: "restricted: unknown connection")
        let node = try StubNode(door: door.port)
        let route = FipswcRoute { _ in (.ready, node.grant()) }
        let frames = try exchange(try route.socketURL(for: link))
        let refusal = frames.compactMap { f -> FipswcFailure? in
            if case .refused(let r) = FipswcWire.classify(f, requestId: ID, subId: "sub") { return FipswcWire.failure(forRefusal: r) }
            return nil
        }.first
        XCTAssertEqual(refusal?.state, .revoked)
    }

    /// FIPS Node off, or Zeus not listening: the route throws the §2.7 state
    /// and opens nothing at all.
    func testNoRouteOpensNothing() {
        for state in [FipswcState.nodeOff, .zeusAsleep, .notInstalled, .unreachable(lastReached: nil)] {
            let route = FipswcRoute { _ in (state, nil) }
            XCTAssertThrowsError(try route.socketURL(for: link)) { err in
                XCTAssertEqual(err as? FipswcFailure, FipswcFailure(state: state))
            }
        }
    }

    /// Another local app that finds the proxy's port gets nothing (no token).
    func testProxyRefusesAWrongPath() throws {
        let door = try StubDoor(wallet: W, refuse: nil)
        let node = try StubNode(door: door.port)
        let route = FipswcRoute { _ in (.ready, node.grant()) }
        let url = try route.socketURL(for: link)
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.path = "/" + String(repeating: "0", count: 32)
        XCTAssertThrowsError(try exchange(parts.url!, timeout: 3))
        XCTAssertTrue(node.tokens.isEmpty)
        XCTAssertTrue(door.received.isEmpty)
    }

    // MARK: - The client: what NWCService sends, on a plain URLSession socket

    private func exchange(_ url: URL, timeout: TimeInterval = 5) throws -> [[Any]] {
        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }
        func send(_ o: [Any]) throws {
            let d = try JSONSerialization.data(withJSONObject: o)
            let done = expectation(description: "send")
            var failed: Error?
            task.send(.string(String(decoding: d, as: UTF8.self))) { failed = $0; done.fulfill() }
            wait(for: [done], timeout: timeout)
            if let failed { throw failed }
        }
        try send(["REQ", "sub", FipswcWire.replyFilter(wallet: W, client: C)])
        try send(["EVENT", ["id": ID, "pubkey": C, "kind": 23194, "created_at": 1, "content": "nip44",
                            "tags": FipswcWire.requestTags(wallet: W), "sig": String(repeating: "0", count: 128)] as [String: Any]])
        var frames: [[Any]] = []
        while !frames.contains(where: { ["EVENT", "CLOSED"].contains($0.first as? String) || ($0.first as? String == "OK" && $0[2] as? Bool == false) }) {
            let got = expectation(description: "frame")
            var frame: [Any]?
            var failed: Error?
            task.receive { r in
                switch r {
                case .success(.string(let s)): frame = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [Any]
                case .success: break
                case .failure(let e): failed = e
                }
                got.fulfill()
            }
            if XCTWaiter.wait(for: [got], timeout: timeout) != .completed { throw URLError(.timedOut) }
            if let failed { throw failed }
            if let frame { frames.append(frame) }
        }
        return frames
    }
}

// MARK: - Stubs (SignerPortKeeperTests uses them too)

/// The node's side of a `stream` grant: a loopback port that wants
/// `token\n`, answers `proof\n`, then splices to the door.
final class StubNode: @unchecked Sendable {
    let token = FipsNodeBridge.hex(FipsNodeBridge.randomBytes(16))
    let proof = FipsNodeBridge.hex(FipsNodeBridge.randomBytes(16))
    private let listener: NWListener
    private let queue = DispatchQueue(label: "StubNode")
    private let lock = NSLock()
    private var _tokens: [String] = []
    var tokens: [String] { lock.lock(); defer { lock.unlock() }; return _tokens }
    private var _lines: [String] = []
    var requestLines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
    private(set) var port: UInt16 = 0

    init(door: UInt16) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        let q = queue
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: q)
            c.receive(minimumIncompleteLength: 33, maximumLength: 33) { d, _, _, _ in
                guard let self, let d, let line = String(data: d, encoding: .utf8) else { c.cancel(); return }
                let tok = line.trimmingCharacters(in: .newlines)
                self.lock.lock(); self._tokens.append(tok); self.lock.unlock()
                guard tok == self.token else { c.cancel(); return }
                c.send(content: Data((self.proof + "\n").utf8), completion: .contentProcessed { _ in })
                let up = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: door)!, using: .tcp)
                up.start(queue: q)
                Self.pipe(up, c)
                // The first bytes on: the WebSocket request head.
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, _, _ in
                    guard let d else { c.cancel(); return }
                    let head = String(decoding: d, as: UTF8.self)
                    self.lock.lock(); self._lines.append(head.components(separatedBy: "\r\n")[0]); self.lock.unlock()
                    up.send(content: d, completion: .contentProcessed { _ in })
                    Self.pipe(c, up)
                }
            }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        port = listener.port?.rawValue ?? 0
    }

    func grant() -> FipsNodeBridge.StreamGrant { .init(local: port, token: token, proof: proof) }

    static func pipe(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, done, err in
            if let d, !d.isEmpty { to.send(content: d, completion: .contentProcessed { _ in }) }
            if done || err != nil { to.cancel(); from.cancel(); return }
            pipe(from, to)
        }
    }

    deinit { listener.cancel() }
}

/// Zeus's door, as far as the wire goes (`FipsDoorPool`): REQ gets EOSE,
/// EVENT gets OK and the wallet's reply to the client's #p, or OK false.
final class StubDoor: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "StubDoor")
    private let lock = NSLock()
    private var _received: [[Any]] = []
    var received: [[Any]] { lock.lock(); defer { lock.unlock() }; return _received }
    private(set) var port: UInt16 = 0
    let wallet: String
    let refuse: String?

    init(wallet: String, refuse: String?) throws {
        self.wallet = wallet
        self.refuse = refuse
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        let q = queue
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: q)
            self?.read(c)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        port = listener.port?.rawValue ?? 0
    }

    private func read(_ c: NWConnection) {
        c.receiveMessage { [weak self] d, _, _, err in
            guard let self, err == nil, let d else { return }
            if let msg = (try? JSONSerialization.jsonObject(with: d)) as? [Any] {
                self.lock.lock(); self._received.append(msg); self.lock.unlock()
                self.answer(msg, on: c)
            }
            self.read(c)
        }
    }

    private func answer(_ msg: [Any], on c: NWConnection) {
        switch msg.first as? String {
        case "REQ":
            send(["EOSE", msg[1]], on: c)
        case "EVENT":
            guard let ev = msg[1] as? [String: Any], let id = ev["id"] as? String, let client = ev["pubkey"] as? String else { return }
            if let refuse { send(["OK", id, false, refuse], on: c); return }
            send(["OK", id, true, ""], on: c)
            send(["EVENT", "sub", ["id": String(repeating: "3", count: 64), "pubkey": wallet, "kind": 23195,
                                   "created_at": 2, "content": "nip44 reply",
                                   "tags": [["p", client], ["e", id]], "sig": String(repeating: "0", count: 128)] as [String: Any]], on: c)
        default:
            send(["NOTICE", "error: not served here"], on: c)
        }
    }

    private func send(_ o: [Any], on c: NWConnection) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "t", metadata: [meta])
        c.send(content: d, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    deinit { listener.cancel() }
}
