import Network
import WebKit
import XCTest
@testable import MediaLogic

/// A loopback web server that counts what it is asked. `answer` gives the
/// whole reply for a path, or nil to drop the connection after reading.
final class CountingServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var seen: [String] = []
    private let answer: (String) -> String?
    var paths: [String] { lock.withLock { seen } }
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    init(answer: @escaping (String) -> String?) throws {
        self.answer = answer
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        let up = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        listener.start(queue: .global())
        guard up.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }

    deinit { listener.cancel() }

    static func page(_ html: String) -> String {
        "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
    }

    static func redirect(_ to: String) -> String {
        "HTTP/1.1 302 Found\r\nLocation: \(to)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: .global())
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            guard let data, let head = String(data: data, encoding: .utf8) else { return c.cancel() }
            let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? "?"
            lock.withLock { seen.append(path) }
            guard let reply = answer(path) else { return c.forceCancel() }
            c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

/// WebKit's side of one mesh request.
final class FakeSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    private(set) var body = Data()
    private(set) var error: Error?
    private(set) var ended = false

    init(_ url: URL, page: URL? = nil) {
        var r = URLRequest(url: url)
        r.mainDocumentURL = page ?? url
        request = r
    }

    func didReceive(_ response: URLResponse) {}
    func didReceive(_ data: Data) { body += data }
    func didFinish() { ended = true }
    func didFailWithError(_ error: Error) { self.error = error; ended = true }
    var text: String { String(decoding: body, as: UTF8.self) }
}

extension XCTestCase {
    /// Waits on the main run loop until `done`, or fails after `limit`.
    @MainActor
    func until(_ what: String, limit: TimeInterval = 10, _ done: @escaping @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(limit)
        while !done() {
            if Date() > end { return XCTFail("timed out: \(what)") }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
