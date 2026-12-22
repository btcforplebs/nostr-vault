import Foundation
import Network

/// A loopback door that carries one request to a mesh site, once. URLSession
/// sends a GET again by itself (three times in all) when the connection drops
/// with no answer, and has no switch for it. On a port other than 80 a GET
/// may do something, so there the request goes through this door: the site
/// gets one connection, whatever URLSession tries (`MeshPageRules.mayRepeat`).
///
/// The path starts with a random token, as the engine's door does, so another
/// app on the device that finds the port gets nothing.
final class MeshOnceDoor: @unchecked Sendable {
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let token = FipsNodeBridge.hex(FipsNodeBridge.randomBytes(16))
    private let queue = DispatchQueue(label: "MeshOnceDoor")
    private var listener: NWListener?
    private var site: NWConnection?
    // On `queue` only.
    private var used = false
    private var sent = false
    private var shut = false

    /// `target` is the site's `http://<literal address>:<port>/…`.
    init?(target: URL) {
        guard target.scheme == "http", let host = target.host,
              let port = NWEndpoint.Port(rawValue: UInt16(exactly: target.port ?? 80) ?? 0), port != .any else { return nil }
        self.host = NWEndpoint.Host(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
        self.port = port
    }

    /// `request`, sent through this door. Nil when the door didn't open.
    func open(for request: URLRequest) async -> URLRequest? {
        guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else { return nil }
        listener = l
        l.newConnectionHandler = { [weak self] in self?.accept($0) }
        let local: UInt16? = await withCheckedContinuation { done in
            var told = false // on `queue` only
            l.stateUpdateHandler = { state in
                guard !told else { return }
                switch state {
                case .ready: told = true; done.resume(returning: l.port?.rawValue)
                case .failed, .cancelled: told = true; done.resume(returning: nil)
                default: break
                }
            }
            l.start(queue: queue)
        }
        guard let local else { return nil }
        parts.host = "127.0.0.1"
        parts.port = Int(local)
        parts.percentEncodedPath = "/" + token + parts.percentEncodedPath
        var out = request
        out.url = parts.url
        return out
    }

    func close() { queue.async { self.shutNow() } }

    /// Shuts the door, then says whether the request may have reached the
    /// site. Nothing is sent after the answer.
    func finish() async -> Bool {
        await withCheckedContinuation { done in
            queue.async {
                self.shutNow()
                done.resume(returning: self.sent)
            }
        }
    }

    // MARK: - On `queue`

    private func shutNow() {
        shut = true
        listener?.cancel()
        site?.cancel()
    }

    private func accept(_ app: NWConnection) {
        app.start(queue: queue)
        readHead(app, Data())
    }

    private func readHead(_ app: NWConnection, _ have: Data) {
        app.receive(minimumIncompleteLength: 1, maximumLength: FipsNodeStreamLogic.maxHead) { [weak self] data, _, done, error in
            guard let self, error == nil, let data else { return app.cancel() }
            let all = have + data
            guard let end = all.range(of: FipsNodeStreamLogic.headEnd) else {
                if done || all.count >= FipsNodeStreamLogic.maxHead { app.cancel() } else { self.readHead(app, all) }
                return
            }
            // One request: a second is URLSession's own repeat.
            guard !self.shut, !self.used, let head = FipsNodeStreamLogic.rewrite(
                head: all[..<end.upperBound], token: self.token, methods: ["GET", "HEAD"]) else { return app.cancel() }
            self.used = true
            self.carry(head, for: app)
        }
    }

    private func carry(_ head: Data, for app: NWConnection) {
        let params = NWParameters.tcp
        params.preferNoProxies = true
        let site = NWConnection(host: host, port: port, using: params)
        self.site = site
        site.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self, !self.shut, !self.sent else { return }
                self.sent = true
                site.send(content: head, completion: .contentProcessed { _ in })
                Self.pipe(site, app)
            case .waiting, .failed:
                // No connection: said at once. The page may ask again, nothing was sent.
                site.cancel()
                app.cancel()
            default: break
            }
        }
        site.start(queue: queue)
    }

    private static func pipe(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            let ended = done || error != nil
            guard let data, !data.isEmpty else {
                if ended { finish(from, to) } else { pipe(from, to) }
                return
            }
            to.send(content: data, completion: .contentProcessed { failed in
                if ended || failed != nil { finish(from, to) } else { pipe(from, to) }
            })
        }
    }

    private static func finish(_ from: NWConnection, _ to: NWConnection) {
        from.cancel()
        to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in to.cancel() })
    }
}
