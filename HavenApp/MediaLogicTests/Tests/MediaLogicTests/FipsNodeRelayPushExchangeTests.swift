import Network
import XCTest
@testable import MediaLogic

/// The browser-relay push's socket loop against a local websocket server
/// (Tron, #3501 must-fix: a page that never answers must not hold the push).
final class FipsNodeRelayPushExchangeTests: XCTestCase {
    /// A websocket server on 127.0.0.1 that answers each EVENT with OK when
    /// `answer` is true, and says nothing at all otherwise.
    private final class WSServer {
        let listener: NWListener
        private var conns: [NWConnection] = []
        private let q = DispatchQueue(label: "ws-test")

        init(answer: Bool) throws {
            let params = NWParameters.tcp
            params.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                self.conns.append(c)
                c.start(queue: self.q)
                if answer { self.serve(c) }
            }
        }

        func start() async -> UInt16 {
            await withCheckedContinuation { cont in
                var done = false
                listener.stateUpdateHandler = { [listener] state in
                    if case .ready = state, !done { done = true; cont.resume(returning: listener.port!.rawValue) }
                }
                listener.start(queue: q)
            }
        }

        private func serve(_ c: NWConnection) {
            c.receiveMessage { [weak self] data, _, _, error in
                guard error == nil, let data, let text = String(data: data, encoding: .utf8),
                      let a = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any],
                      let ev = a.last as? [String: Any], let id = ev["id"] as? String else { return }
                let ok = try! JSONSerialization.data(withJSONObject: ["OK", id, true, ""])
                let meta = NWProtocolWebSocket.Metadata(opcode: .text)
                c.send(content: ok, contentContext: .init(identifier: "ok", metadata: [meta]), completion: .idempotent)
                self?.serve(c)
            }
        }

        func stop() {
            conns.forEach { $0.cancel() }
            listener.cancel()
        }
    }

    private final class Box: @unchecked Sendable {
        var out: (acks: [(id: String, accepted: Bool, message: String)], error: String?)?
    }

    private let frames = FipsNodeRelayPush.frames(eventsJSON:
        #"[{"id":"aa","pubkey":"p","kind":1,"created_at":1,"tags":[],"content":"x","sig":"s"},{"id":"bb","pubkey":"p","kind":1,"created_at":2,"tags":[],"content":"y","sig":"s"}]"#)!

    func testSilentPageEndsAtTheDeadline() async throws {
        let server = try WSServer(answer: false)
        defer { server.stop() }
        let port = await server.start()
        let url = URL(string: "ws://127.0.0.1:\(port)/")!
        let frames = self.frames
        // A push that ignores its deadline hangs: fail the test instead.
        let done = expectation(description: "push ended")
        let box = Box()
        Task {
            box.out = await FipsNodeRelayPush.exchange(url: url, frames: frames, timeout: 1)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 8)
        guard let out = box.out else { return XCTFail("the push did not end at its deadline") }
        XCTAssertTrue(out.acks.isEmpty)
        XCTAssertNotNil(out.error)
        XCTAssertFalse(FipsNodeRelayPush.result(ids: ["aa", "bb"], acks: out.acks, error: out.error).contains(#""ok":true"#))
    }

    func testAnsweringPageAcksEveryNote() async throws {
        let server = try WSServer(answer: true)
        defer { server.stop() }
        let port = await server.start()
        let out = await FipsNodeRelayPush.exchange(url: URL(string: "ws://127.0.0.1:\(port)/")!, frames: frames, timeout: 5)
        XCTAssertNil(out.error)
        XCTAssertEqual(Set(out.acks.map(\.id)), ["aa", "bb"])
    }
}
