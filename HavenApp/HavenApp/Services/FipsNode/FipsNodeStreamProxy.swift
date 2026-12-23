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
    let queue = DispatchQueue(label: "FipsNodeStreamProxy")
    /// How long a port that takes the call may be silent before it is given up.
    let patience: TimeInterval
    /// Guards everything below.
    private let lock = NSLock()
    private var open: (listener: NWListener, closed: DispatchSemaphore)?
    private var stopped = false
    /// The check now running: the port it dials from, signalled when that call comes in.
    private var check: (from: UInt16, seen: DispatchSemaphore)?
    private(set) var port: UInt16 = 0

    init(patience: TimeInterval = 10, grant: @escaping Grant) {
        self.patience = patience
        self.grant = grant
    }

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
        check?.seen.signal() // a check under way has nothing left to wait for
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

    /// `healthy`, `slow`, `untested`: left alone. `reopened`: it was dead.
    /// `silent`: takes calls that never arrive here (another app has the
    /// number, or we are stuck); nothing was closed. `lost`: dead, and its
    /// number could not be had back.
    enum Revival { case healthy, slow, untested, reopened, silent, lost }

    /// iOS can close the port while the app is suspended, without a word to
    /// the listener. Tests it, and if it is dead opens it again on the same
    /// port, so the URL Go has still works. Only a refused call means dead: a
    /// busy phone can be slow to see one, and closing the port then would lose
    /// the requests waiting on it.
    ///
    /// The token stays the same too, or every reopening would cost a login.
    /// An app that held the number meanwhile may have seen it in Go's URL. It
    /// could then reach the signer's door, but without our client key it can't
    /// sign as us or read a reply.
    ///
    /// One call at a time (`SignerPortKeeper`). Blocks: usually for
    /// milliseconds, `patience` for a silent port, about 13 s at worst for a
    /// dead one that won't open.
    func revive() -> Revival {
        // With no listener of ours (`.lost` before) there is nothing to test.
        if isOpen {
            switch dial(for: patience) {
            case .seen(let after): return after > 2 ? .slow : .healthy
            case .untested: return .untested
            case .unseen: return .silent
            case .refused: break
            }
        }
        for wait in [0, 0.1, 0.3] where !isStopped {
            Thread.sleep(forTimeInterval: wait)
            closeListener()
            guard listen(on: NWEndpoint.Port(rawValue: port) ?? .any) else { continue }
            if case .refused = dial(for: 1) { continue }
            return .reopened
        }
        closeListener()
        return .lost
    }

    /// A new proxy to the same signer, with its own port and token.
    func replacement() -> FipsNodeStreamProxy { FipsNodeStreamProxy(patience: patience, grant: grant) }

    /// Closes the listener and waits until its port is free.
    private func closeListener() {
        lock.lock()
        let old = open
        open = nil
        lock.unlock()
        old?.listener.cancel()
        _ = old?.closed.wait(timeout: .now() + 1)
    }

    private enum Dialed { case seen(after: TimeInterval), unseen, refused, untested }

    /// Dials the port the way Go does, and says whether the call came in
    /// here. Another app may have taken the number, so an open port alone
    /// proves nothing; and nothing is sent, so it never sees the token.
    private func dial(for limit: TimeInterval) -> Dialed {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return .untested }
        defer { close(fd) }
        var from = Self.loopback(0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard Self.withAddress(&from, { bind(fd, $0, size) }) == 0,
              Self.withAddress(&from, { getsockname(fd, $0, &size) }) == 0 else { return .untested }
        let seen = DispatchSemaphore(value: 0)
        lock.lock()
        check = (UInt16(bigEndian: from.sin_port), seen)
        lock.unlock()
        defer { lock.lock(); check = nil; lock.unlock() }
        var to = Self.loopback(port)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let start = DispatchTime.now()
        if Self.withAddress(&to, { connect(fd, $0, size) }) != 0 {
            if errno == ECONNREFUSED { return .refused }
            guard errno == EINPROGRESS else { return .untested }
        }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while poll(&p, 1, Int32(limit * 1000)) < 0, errno == EINTR {}
        var err: Int32 = 0, len = socklen_t(MemoryLayout<Int32>.size)
        // Refused only: `isCheck` hanging up on us can show here as a reset.
        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == ECONNREFUSED { return .refused }
        guard seen.wait(timeout: start + limit) == .success, !isStopped else { return .unseen }
        return .seen(after: Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9)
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

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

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
