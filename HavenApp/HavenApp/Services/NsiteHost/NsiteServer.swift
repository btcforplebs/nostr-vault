#if os(macOS)
import Foundation
import Network
import CryptoKit

/// Serves one nsite: each request goes through the manifest (path to
/// sha256, `NsiteHostLogic.route`) to a blob from `blob`. Bound to one
/// address: the FIPS mesh address (the hosted site, blobs from the Vault's
/// Blossom store) or loopback on a free port (the preview, blobs from the
/// picked folder). One request per connection.
final class NsiteServer {
    enum Event { case ready(UInt16), failed(String) }

    private let manifest: [String: String]
    private let blob: (String) async -> Data?
    private let listener: NWListener
    private let queue = DispatchQueue(label: "nsite.server")
    private static let maxHead = 16 * 1024

    /// `host` nil binds 127.0.0.1 on a free port (the preview).
    init(manifest: [String: String], host: String?, port: UInt16,
         blob: @escaping (String) async -> Data?, onEvent: @escaping (Event) -> Void) throws {
        self.manifest = manifest
        self.blob = blob
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let h: NWEndpoint.Host = host.map { NWEndpoint.Host($0) } ?? .ipv4(.loopback)
        params.requiredLocalEndpoint = .hostPort(host: h, port: host == nil ? .any : (NWEndpoint.Port(rawValue: port) ?? .any))
        listener = try NWListener(using: params)
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: onEvent(.ready(listener?.port?.rawValue ?? port))
            case .failed(let e): onEvent(.failed("\(e)"))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        receiveHead(c, soFar: Data())
        // A client that never finishes its head is dropped.
        queue.asyncAfter(deadline: .now() + 30) { if c.state != .cancelled { c.cancel() } }
    }

    private func receiveHead(_ c: NWConnection, soFar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self else { c.cancel(); return }
            var head = soFar
            if let data { head.append(data) }
            if let end = head.range(of: Data("\r\n\r\n".utf8)) {
                let route = NsiteHostLogic.route(head[..<end.lowerBound], manifest: self.manifest)
                Task { await self.answer(c, route) }
            } else if error != nil || done || head.count > Self.maxHead {
                c.cancel()
            } else {
                self.receiveHead(c, soFar: head)
            }
        }
    }

    private func answer(_ c: NWConnection, _ route: NsiteHostLogic.Route) async {
        let reply: Data
        switch route {
        case let .plain(status, reason, text, withBody):
            reply = NsiteHostLogic.response(status: status, reason: reason, contentType: "text/plain; charset=utf-8",
                                            body: Data(text.utf8), includeBody: withBody)
        case let .blob(sha, status, type, withBody):
            // A blob that is missing or does not hash to its name is never served.
            if let data = await blob(sha),
               SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha {
                reply = NsiteHostLogic.response(status: status, reason: NsiteHostLogic.reason(status),
                                                contentType: type, body: data, includeBody: withBody)
            } else {
                reply = NsiteHostLogic.response(status: 502, reason: "Bad Gateway", contentType: "text/plain; charset=utf-8",
                                                body: Data("Blob not in the vault\n".utf8), includeBody: withBody)
            }
        }
        c.send(content: reply, completion: .contentProcessed { _ in c.cancel() })
    }
}
#endif
