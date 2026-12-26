import Network
import XCTest

/// A media server on `[::1]`: takes every `PUT /upload` with a full blob
/// descriptor, and answers each GET as the test says.
final class StubMediaServer: @unchecked Sendable {
    enum Reply { case status(Int), silence }
    struct Ask { let method: String, target: String, head: String }

    private(set) var base = ""
    private let listener: NWListener
    private let lock = NSLock()
    private var gets: [Ask] = []
    private var puts = 0
    private var open: [NWConnection] = []
    /// The number of this ask, from 1, and its path with query.
    private let onGet: @Sendable (Int, String) -> Reply

    var asks: [Ask] { lock.withLock { gets } }
    var uploads: Int { lock.withLock { puts } }

    init(onGet: @escaping @Sendable (Int, String) -> Reply) async throws {
        self.onGet = onGet
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "::1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.lock.withLock { self?.open.append(connection) }
            connection.start(queue: .global())
            self?.read(connection, Data())
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready, .failed: listener.stateUpdateHandler = nil; ready.resume()
                default: break
                }
            }
            listener.start(queue: .global())
        }
        base = "http://[::1]:\(try XCTUnwrap(listener.port).rawValue)"
    }

    func stop() {
        listener.cancel()
        lock.withLock { open }.forEach { $0.cancel() }
    }

    private func read(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            let all = soFar + (data ?? Data())
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if !done, error == nil { self.read(connection, all) }
                return
            }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
            let length = head.lowercased().components(separatedBy: "content-length: ").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            guard all.count - end.upperBound >= length else {
                if !done, error == nil { self.read(connection, all) }
                return
            }
            self.answer(connection, head)
        }
    }

    private func answer(_ connection: NWConnection, _ head: String) {
        let line = head.prefix { $0 != "\r" && $0 != "\r\n" }.split(separator: " ").map(String.init)
        guard line.count >= 2 else { return connection.cancel() }
        if line[0] == "PUT" {
            lock.withLock { puts += 1 }
            let sha = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("x-sha-256: ") }
                .map { String($0.dropFirst(11)) } ?? String(repeating: "ab", count: 32)
            return send(connection, 200, #"{"url":"\#(base)/\#(sha).jpg","sha256":"\#(sha)","size":4,"type":"image/jpeg","uploaded":1}"#)
        }
        let number = lock.withLock { () -> Int in
            gets.append(Ask(method: line[0], target: line[1], head: head))
            return gets.count
        }
        if case .status(let code) = onGet(number, line[1]) { send(connection, code, "x") }
    }

    private func send(_ connection: NWConnection, _ code: Int, _ body: String) {
        let reply = "HTTP/1.1 \(code) Test\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
