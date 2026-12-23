import Foundation
import Network

/// A loopback TCP port Go's NIP-46 WebSocket dials, joined to a FIPS Node
/// `stream` (spec §1.4 step 2). For each connection: check the path token,
/// get a stream grant, connect to `127.0.0.1:<local>`, send `token\n`, check
/// `proof\n`, then pass the request on (token taken off the path) and splice
/// both ways. Go never sees the stream's token and nothing goes to a relay.
final class FipsNodeStreamProxy: @unchecked Sendable {
    /// A grant for one new stream; nil when the signer can't be reached now.
    typealias Grant = () -> FipsNodeBridge.StreamGrant?

    let token = FipsNodeBridge.hex(FipsNodeBridge.randomBytes(16))
    private let grant: Grant
    private let queue = DispatchQueue(label: "FipsNodeStreamProxy")
    /// Guards everything below.
    private let lock = NSLock()
    private var open: (listener: NWListener, closed: DispatchSemaphore)?
    private var stopped = false
    /// The check now running: the port it dials from, signalled when that call comes in.
    private var check: (from: UInt16, seen: DispatchSemaphore)?
    private(set) var port: UInt16 = 0

    init(grant: @escaping Grant) { self.grant = grant }

    /// Starts listening on 127.0.0.1; the ws URL for Go, or nil.
    func start() -> String? {
        guard listen(on: .any) else { stop(); return nil }
        return FipsNodeStreamLogic.websocketURL(port: port, token: token)
    }

    func stop() {
        lock.lock()
        stopped = true
        let l = open?.listener
        open = nil
        lock.unlock()
        l?.cancel()
    }

    private func listen(on want: NWEndpoint.Port) -> Bool {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: want)
        // Not even to reopen: another app that allows it too could share the port.
        params.allowLocalEndpointReuse = false
        guard let l = try? NWListener(using: params) else { return false }
        let settled = DispatchSemaphore(value: 0), closed = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { st in
            switch st {
            case .ready, .failed: settled.signal()
            case .cancelled: settled.signal(); closed.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        _ = settled.wait(timeout: .now() + 3)
        guard case .ready = l.state, let got = l.port?.rawValue, got != 0 else { l.cancel(); return false }
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { l.cancel(); return false }
        port = got
        open = (l, closed)
        return true
    }

    // MARK: - After the app was suspended

    enum Revival { case healthy, reopened, lost }

    /// iOS can close the port while the app is suspended, without a word to
    /// the listener. Tests it, and if it is dead opens it again on the same
    /// port and token, so the URL Go has still works. `.lost`: the port could
    /// not be had back. A healthy port and its open connections are left
    /// alone. Blocks for up to a few seconds, and one call at a time
    /// (`SignerPortKeeper`).
    func revive() -> Revival {
        if answers() { return .healthy }
        for wait in [0, 0.1, 0.3] {
            Thread.sleep(forTimeInterval: wait)
            closeListener()
            if listen(on: NWEndpoint.Port(rawValue: port) ?? .any), answers() { return .reopened }
        }
        closeListener()
        return .lost
    }

    /// A new proxy to the same signer, with its own port and token.
    func replacement() -> FipsNodeStreamProxy { FipsNodeStreamProxy(grant: grant) }

    /// Closes the listener and waits until its port is free.
    private func closeListener() {
        lock.lock()
        let old = open
        open = nil
        lock.unlock()
        old?.listener.cancel()
        _ = old?.closed.wait(timeout: .now() + 1)
    }

    /// Dials the port the way Go does, and says whether the call came in
    /// here. Another app may have taken the number, so an open port alone
    /// proves nothing; and nothing is sent, so it never sees the token.
    private func answers(within limit: TimeInterval = 2) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true } // can't test it, and couldn't reopen it either
        defer { close(fd) }
        var from = Self.loopback(0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard Self.withAddress(&from, { bind(fd, $0, size) }) == 0,
              Self.withAddress(&from, { getsockname(fd, $0, &size) }) == 0 else { return true }
        let seen = DispatchSemaphore(value: 0)
        lock.lock()
        check = (UInt16(bigEndian: from.sin_port), seen)
        lock.unlock()
        defer { lock.lock(); check = nil; lock.unlock() }
        var to = Self.loopback(port)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        guard Self.withAddress(&to, { connect(fd, $0, size) }) == 0 || errno == EINPROGRESS else { return false }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var err: Int32 = 0, len = socklen_t(MemoryLayout<Int32>.size)
        guard poll(&p, 1, Int32(limit * 1000)) == 1,
              getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else { return false }
        return seen.wait(timeout: .now() + limit) == .success
    }

    private static func loopback(_ port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        return a
    }

    private static func withAddress(_ a: inout sockaddr_in, _ call: (UnsafeMutablePointer<sockaddr>) -> Int32) -> Int32 {
        withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, call) }
    }

    private func isCheck(_ c: NWConnection) -> Bool {
        guard case .hostPort(_, let from) = c.endpoint else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let check, check.from == from.rawValue else { return false }
        check.seen.signal()
        return true
    }

    /// Has a listener: false after `stop` or a `.lost` port.
    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return open != nil }

    /// Tests cancel it to close the port behind the proxy's back, as iOS does.
    var listenerForTests: NWListener? { lock.lock(); defer { lock.unlock() }; return open?.listener }

    // MARK: - Connections

    private func accept(_ app: NWConnection) {
        if isCheck(app) { app.cancel(); return }
        app.start(queue: queue)
        readHead(app, Data())
    }

    private func readHead(_ app: NWConnection, _ have: Data) {
        app.receive(minimumIncompleteLength: 1, maximumLength: FipsNodeStreamLogic.maxHead) { [weak self] d, _, done, err in
            guard let self, err == nil, let d else { app.cancel(); return }
            let all = have + d
            guard let end = all.range(of: FipsNodeStreamLogic.headEnd) else {
                if done || all.count >= FipsNodeStreamLogic.maxHead { app.cancel() } else { self.readHead(app, all) }
                return
            }
            guard let head = FipsNodeStreamLogic.rewrite(head: all[..<end.upperBound], token: self.token) else {
                app.cancel(); return
            }
            self.openStream(app, first: head + all[end.upperBound...])
        }
    }

    private func openStream(_ app: NWConnection, first: Data) {
        // The bridge round trip blocks: off this queue.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, let g = self.grant(), let port = NWEndpoint.Port(rawValue: g.local) else { app.cancel(); return }
            let node = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            node.start(queue: self.queue)
            node.send(content: Data((g.token + "\n").utf8), completion: .contentProcessed { _ in })
            node.receive(minimumIncompleteLength: 33, maximumLength: 33) { d, _, _, err in
                guard err == nil, let d, FipsNodeStreamLogic.proofOK(d, proof: g.proof) else {
                    node.cancel(); app.cancel(); return
                }
                node.send(content: first, completion: .contentProcessed { _ in })
                Self.pipe(app, node)
                Self.pipe(node, app)
            }
        }
    }

    private static func pipe(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, done, err in
            if let d, !d.isEmpty { to.send(content: d, completion: .contentProcessed { _ in }) }
            if done || err != nil {
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                from.cancel()
                return
            }
            pipe(from, to)
        }
    }
}
