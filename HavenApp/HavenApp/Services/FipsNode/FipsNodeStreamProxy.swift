import Foundation
import Network

/// A loopback TCP port Go's NIP-46 WebSocket dials, joined to a FIPS Node
/// `stream` (spec §1.4 step 2). For each connection: check the path token,
/// get a stream grant, connect to `127.0.0.1:<local>`, send `token\n`, check
/// `proof\n`, then pass the request on (token taken off the path) and splice
/// both ways. Go never sees the stream's token and nothing goes to a relay.
final class FipsNodeStreamProxy: @unchecked Sendable {
    /// A grant for one new stream; nil when the signer can't be reached now.
    typealias Grant = () -> FipsBridgeV2Client.StreamGrant?

    let token = FipsBridgeV2.hex(FipsBridgeV2.randomBytes(16))
    private let grant: Grant
    private let queue = DispatchQueue(label: "FipsNodeStreamProxy")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0

    init(grant: @escaping Grant) { self.grant = grant }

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
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        listener = l
        guard ready.wait(timeout: .now() + 3) == .success, port != 0 else { stop(); return nil }
        return FipsNodeStreamLogic.websocketURL(port: port, token: token)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ app: NWConnection) {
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
