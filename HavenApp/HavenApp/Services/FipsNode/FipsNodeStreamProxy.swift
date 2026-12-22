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
    private let queue = DispatchQueue(label: "FipsNodeStreamProxy")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var stopped = false
    private var live: [ObjectIdentifier: NWConnection] = [:]

    init(grant: @escaping Grant) {
        way = { grant().map(Way.stream) }
        vault = false
    }

    /// To an Archy vault: `way` is asked for every connection.
    init(vault way: @escaping () -> Way?) {
        self.way = way
        vault = true
    }

    /// Starts listening on 127.0.0.1; the ws URL for Go, or nil.
    func start() -> String? {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = false
        guard let l = try? NWListener(using: params) else { return nil }
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready: self?.port = l.port?.rawValue ?? 0; ready.signal()
            case .failed: ready.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { c.cancel(); return }
            self.accept(c)
        }
        l.start(queue: queue)
        listener = l
        guard ready.wait(timeout: .now() + 3) == .success, port != 0 else { stop(); return nil }
        return FipsNodeStreamLogic.websocketURL(port: port, token: token)
    }

    /// Whether the port still takes connections. iOS closes it under a
    /// suspended app, and the listener doesn't always say so.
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

    /// Closes the port and ends what is under way.
    func stop() {
        listener?.cancel()
        listener = nil
        lock.lock()
        stopped = true
        let open = Array(live.values)
        live = [:]
        lock.unlock()
        open.forEach { $0.cancel() }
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
