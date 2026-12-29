import Foundation
import Network

/// A loopback TCP port Go's NIP-46 WebSocket dials, joined to a FIPS Node
/// `stream` (spec §1.4 step 2). For each connection: check the path token,
/// get a stream grant, connect to `127.0.0.1:<local>`, send `token\n`, check
/// `proof\n`, then pass the request on (token taken off the path) and splice
/// both ways. Go never sees the stream's token and nothing goes to a relay.
///
/// An Archy vault (ArchyVaultRoute) uses the same port with `vault`: any HTTP
/// request, one per connection, over a `stream` or, on the Mac, straight to
/// the node's fd address through FIPS Node's tunnel.
final class FipsNodeStreamProxy: @unchecked Sendable {
    /// A grant for one new stream; nil when the signer can't be reached now.
    typealias Grant = () -> FipsNodeBridge.StreamGrant?

    /// How one connection gets to the far door.
    enum Way {
        case stream(FipsNodeBridge.StreamGrant)
        /// `onMesh` is asked once connected, before a byte is sent: false (the
        /// connection left by the home network) drops it.
        case direct(host: NWEndpoint.Host, port: UInt16, onMesh: (NWConnection) -> Bool)
    }

    let token = FipsNodeBridge.hex(FipsNodeBridge.randomBytes(16))
    private let way: () -> Way?
    private let vault: Bool
    let queue = DispatchQueue(label: "FipsNodeStreamProxy")
    /// How long a port that takes the call may be silent before it is given up.
    let patience: TimeInterval
    /// Guards everything below.
    private let lock = NSLock()
    private var listening: (listener: NWListener, closed: DispatchSemaphore)?
    private var stopped = false
    /// The check now running: the port it dials from, signalled when that call comes in.
    private var check: (from: UInt16, seen: DispatchSemaphore)?
    private(set) var port: UInt16 = 0

    /// The connections under way, so `stop` can end them.
    private var live: [ObjectIdentifier: NWConnection] = [:]

    private init(patience: TimeInterval, vault: Bool, way: @escaping () -> Way?) {
        self.patience = patience
        self.vault = vault
        self.way = way
    }

    convenience init(patience: TimeInterval = 10, grant: @escaping Grant) {
        self.init(patience: patience, vault: false, way: { grant().map(Way.stream) })
    }

    /// To an Archy vault: `way` is asked for every connection.
    convenience init(vault way: @escaping () -> Way?) {
        self.init(patience: 10, vault: true, way: way)
    }

    /// Starts listening on 127.0.0.1; the ws URL for Go, or nil.
    func start() -> String? {
        guard listen(on: .any) else { stop(); return nil }
        return FipsNodeStreamLogic.websocketURL(port: port, token: token)
    }

    /// Closes the port and ends what is under way.
    func stop() {
        lock.lock()
        stopped = true
        let l = listening?.listener
        listening = nil
        check?.seen.signal() // a check under way has nothing left to wait for
        let open = Array(live.values)
        live = [:]
        lock.unlock()
        l?.cancel()
        open.forEach { $0.cancel() }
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
        l.newConnectionHandler = { [weak self] c in
            guard let self else { c.cancel(); return }
            self.accept(c)
        }
        l.start(queue: queue)
        _ = settled.wait(timeout: .now() + 3)
        guard case .ready = l.state, let got = l.port?.rawValue, got != 0 else { l.cancel(); return false }
        lock.lock()
        let keep = !stopped
        if keep {
            port = got
            listening = (l, closed)
        }
        lock.unlock()
        if !keep { l.cancel() }
        return keep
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
        if let alive = test() { return alive }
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

    /// `revive`'s test alone, nothing is opened or closed: `healthy`, `slow`,
    /// `untested`, `silent`, or nil for a dead port. One call at a time.
    func test() -> Revival? {
        // With no listener of ours (`.lost` before) there is nothing to test.
        guard isOpen else { return nil }
        switch dial(for: patience) {
        case .seen(let after): return after > 2 ? .slow : .healthy
        case .untested: return .untested
        case .unseen: return .silent
        case .refused: return nil
        }
    }

    /// A new proxy to the same place and of the same kind, with its own port
    /// and token.
    func replacement() -> FipsNodeStreamProxy { FipsNodeStreamProxy(patience: patience, vault: vault, way: way) }

    /// Closes the listener and waits until its port is free. Connections
    /// already open are left alone.
    func closeListener() {
        lock.lock()
        let old = listening
        listening = nil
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
    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return listening != nil }

    /// Some connection through it is still open.
    var hasConnections: Bool { lock.lock(); defer { lock.unlock() }; return !live.isEmpty }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Tests cancel it to close the port behind the proxy's back, as iOS does.
    var listenerForTests: NWListener? { lock.lock(); defer { lock.unlock() }; return listening?.listener }

    // MARK: - Connections

    /// Whether the port still takes connections (an Archy vault's check; the
    /// signer's is `revive`). iOS closes it under a suspended app, and the
    /// listener doesn't always say so.
    func answers() -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = port.bigEndian
        to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        } }
    }

    /// Kept until it closes, so `stop` can end it. False: stopped already.
    private func keep(_ c: NWConnection) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return false }
        live[ObjectIdentifier(c)] = c
        return true
    }

    /// Lets go of `c` once it has closed.
    private func watchClose(_ c: NWConnection) {
        c.stateUpdateHandler = { [weak self, weak c] state in
            // A failed one still hands over what it had read (`pipe`).
            guard let self, let c else { return }
            switch state {
            case .failed, .cancelled:
                self.lock.lock()
                self.live[ObjectIdentifier(c)] = nil
                self.lock.unlock()
            default: break
            }
        }
    }

    private func accept(_ app: NWConnection) {
        if isCheck(app) { app.cancel(); return }
        guard keep(app) else { app.cancel(); return }
        watchClose(app)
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
            let rest = Data(all[end.upperBound...])
            if self.vault {
                guard let v = FipsNodeStreamLogic.vaultRewrite(head: Data(all[..<end.upperBound]), token: self.token),
                      Int64(rest.count) <= v.body else { app.cancel(); return }
                self.open(app, first: v.head + rest, left: v.body - Int64(rest.count))
                return
            }
            guard let head = FipsNodeStreamLogic.rewrite(head: all[..<end.upperBound], token: self.token) else {
                app.cancel(); return
            }
            self.open(app, first: head + rest, left: nil)
        }
    }

    /// `left`: how much more the app may send on this connection, nil for no limit.
    private func open(_ app: NWConnection, first: Data, left: Int64?) {
        // The bridge round trip blocks: off this queue.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, let way = self.way() else { app.cancel(); return }
            switch way {
            case .stream(let g):
                guard let port = NWEndpoint.Port(rawValue: g.local) else { app.cancel(); return }
                let node = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
                guard self.keep(node) else { node.cancel(); app.cancel(); return }
                self.watchClose(node)
                node.start(queue: self.queue)
                node.send(content: Data((g.token + "\n").utf8), completion: .contentProcessed { _ in })
                node.receive(minimumIncompleteLength: 33, maximumLength: 33) { d, _, _, err in
                    guard err == nil, let d, FipsNodeStreamLogic.proofOK(d, proof: g.proof) else {
                        node.cancel(); app.cancel(); return
                    }
                    Self.splice(app, node, first: first, left: left)
                }
            case .direct(let host, let port, let onMesh):
                guard let port = NWEndpoint.Port(rawValue: port) else { app.cancel(); return }
                let tcp = NWProtocolTCP.Options()
                tcp.connectionTimeout = 20
                let params = NWParameters(tls: nil, tcp: tcp)
                params.preferNoProxies = true
                let node = NWConnection(host: host, port: port, using: params)
                guard self.keep(node) else { node.cancel(); app.cancel(); return }
                node.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        self.watchClose(node)
                        guard onMesh(node) else { node.cancel(); app.cancel(); return }
                        Self.splice(app, node, first: first, left: left)
                    case .waiting, .failed:
                        // No route or refused: said now, never retried on a
                        // network that comes up later.
                        self.watchClose(node)
                        node.cancel(); app.cancel()
                    case .cancelled:
                        // Stopped while it dialled.
                        self.watchClose(node)
                        app.cancel()
                    default: break
                    }
                }
                node.start(queue: self.queue)
            }
        }
    }

    private static func splice(_ app: NWConnection, _ node: NWConnection, first: Data, left: Int64?) {
        node.send(content: first, completion: .contentProcessed { _ in })
        pipe(app, node, left: left)
        pipe(node, app, left: nil)
    }

    /// Reads on only once the other side took what was read, so a large file
    /// over a slow mesh never piles up in memory.
    private static func pipe(_ from: NWConnection, _ to: NWConnection, left: Int64?) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, done, err in
            let ended = done || err != nil
            func finish() {
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                from.cancel()
            }
            guard let d, !d.isEmpty else {
                if ended { finish() } else { pipe(from, to, left: left) }
                return
            }
            // A second request on this connection would carry the token on.
            if let left, Int64(d.count) > left { from.cancel(); to.cancel(); return }
            to.send(content: d, completion: .contentProcessed { failed in
                if failed != nil { from.cancel(); to.cancel(); return }
                if ended { finish() } else { pipe(from, to, left: left.map { $0 - Int64(d.count) }) }
            })
        }
    }
}
