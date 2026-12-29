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

    /// The engine door's word that a request never left (nvfips.h): the
    /// request's own `X-Nvfips-Attempt` said back.
    static let neverLeft = "HTTP/1.1 504 Not Connected\r\nX-Nvfips-Not-Connected: {attempt}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"

    /// The `X-Nvfips-Attempt` of each request, "" without one.
    private(set) var attempts: [String] = []

    private func serve(_ c: NWConnection) {
        c.start(queue: .global())
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            guard let data, let head = String(data: data, encoding: .utf8) else { return c.cancel() }
            let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? "?"
            let attempt = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("x-nvfips-attempt: ") }?.dropFirst(18) ?? ""
            lock.withLock { seen.append(path); attempts.append(String(attempt)) }
            guard let reply = answer(path)?.replacingOccurrences(of: "{attempt}", with: attempt) else { return c.forceCancel() }
            c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

/// A server that takes no connection until `letIn()`, then reads and drops
/// each request: its waiting line is kept full (Tron's probe).
final class LateServer: @unchecked Sendable {
    private let fd = socket(AF_INET, SOCK_STREAM, 0)
    private(set) var port = 0
    private var line: [Int32] = []
    private let lock = NSLock()
    private var seen: [String] = []
    /// The first line of each request.
    var heads: [String] { lock.withLock { seen } }

    init() {
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(fd, $0, size)
                _ = getsockname(fd, $0, &size)
                listen(fd, 1)
                for _ in 0..<6 {
                    let c = socket(AF_INET, SOCK_STREAM, 0)
                    _ = fcntl(c, F_SETFL, O_NONBLOCK)
                    _ = connect(c, $0, size)
                    line.append(c)
                }
            }
        }
        port = Int(UInt16(bigEndian: a.sin_port))
    }

    deinit { close(fd) }

    func letIn() {
        line.forEach { close($0) }
        let fd = self.fd
        Thread.detachNewThread { [weak self] in
            while case let c = accept(fd, nil, nil), c >= 0 {
                Thread.detachNewThread {
                    var bytes = [UInt8](repeating: 0, count: 4096)
                    let n = read(c, &bytes, bytes.count)
                    if n > 0, let head = String(decoding: bytes[..<n], as: UTF8.self).components(separatedBy: "\r\n").first {
                        self?.lock.withLock { self?.seen.append(head) }
                    }
                    close(c)
                }
            }
        }
    }
}

#if os(macOS)
/// WebKit's own target of a menu item.
final class MenuTarget: NSObject {
    private(set) var picked = false
    @objc func pick() { picked = true }
}
#endif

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
