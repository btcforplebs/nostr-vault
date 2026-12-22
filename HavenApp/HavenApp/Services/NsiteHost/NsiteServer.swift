#if os(macOS) || os(iOS)
import Foundation
import Network

/// Serves one nsite: each request goes through the manifest (path to
/// sha256, `NsiteHostLogic.route`) to a blob file from `blob`. Bound to one
/// address: the FIPS mesh address (the hosted site, blobs from the Vault's
/// Blossom store) or loopback on a free port (the preview, the picked
/// files). One request per connection.
///
/// Anyone on the mesh can reach the hosted site, so it is bounded (Tron):
/// at most `maxConnections` at once (the rest are closed at accept), a
/// request head must arrive within `headTimeout`, and files are streamed in
/// `chunk`-sized pieces from disk, never read whole into memory, and a
/// connection lives `maxLifetime` at most.
final class NsiteServer {
    enum Event { case ready(UInt16), failed(String) }

    static let maxConnections = 32
    static let headTimeout: TimeInterval = 10
    static let chunk = 64 * 1024
    /// Longest a connection lives, request and reply together.
    static let maxLifetime: TimeInterval = 300
    private static let maxHead = 16 * 1024

    private let manifest: [String: String]
    private let blob: (String) async -> URL?
    private let listener: NWListener
    private let queue = DispatchQueue(label: "nsite.server")
    private var open = 0

    /// `host` nil binds 127.0.0.1 on a free port (the preview). `blob` gives
    /// a local file whose content hashes to the sha256 asked for.
    init(manifest: [String: String], host: String?, port: UInt16,
         blob: @escaping (String) async -> URL?, onEvent: @escaping (Event) -> Void) throws {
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
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    // Everything below runs on `queue`.

    private func accept(_ c: NWConnection) {
        guard open < Self.maxConnections else { c.cancel(); return }
        open += 1
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.open -= 1
                self?.headDone.remove(ObjectIdentifier(c))
                c.stateUpdateHandler = nil
            default: break
            }
        }
        c.start(queue: queue)
        receiveHead(c, soFar: Data())
        queue.asyncAfter(deadline: .now() + Self.headTimeout) { [weak self] in
            // Still no complete request: dropped.
            if self?.headDone.contains(ObjectIdentifier(c)) == false, c.state != .cancelled { c.cancel() }
        }
        // A reader that stalls can't hold a slot for ever.
        queue.asyncAfter(deadline: .now() + Self.maxLifetime) { if c.state != .cancelled { c.cancel() } }
    }

    private var headDone: Set<ObjectIdentifier> = []

    private func receiveHead(_ c: NWConnection, soFar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self else { c.cancel(); return }
            var head = soFar
            if let data { head.append(data) }
            if let end = head.range(of: Data("\r\n\r\n".utf8)) {
                self.headDone.insert(ObjectIdentifier(c))
                let route = NsiteHostLogic.route(head[..<end.lowerBound], manifest: self.manifest)
                Task { await self.answer(c, route) }
            } else if error != nil || done || head.count > Self.maxHead {
                c.cancel()
            } else {
                self.receiveHead(c, soFar: head)
            }
        }
    }

    private func finish(_ c: NWConnection, _ reply: Data) {
        queue.async {
            c.send(content: reply, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    private func answer(_ c: NWConnection, _ route: NsiteHostLogic.Route) async {
        switch route {
        case let .plain(status, reason, text, withBody):
            finish(c, NsiteHostLogic.response(status: status, reason: reason, contentType: "text/plain; charset=utf-8",
                                              body: Data(text.utf8), includeBody: withBody))
        case let .blob(sha, status, type, withBody):
            guard let file = await blob(sha), let handle = try? FileHandle(forReadingFrom: file),
                  let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                finish(c, NsiteHostLogic.response(status: 502, reason: "Bad Gateway", contentType: "text/plain; charset=utf-8",
                                                  body: Data("Blob not in the vault\n".utf8), includeBody: withBody))
                return
            }
            let head = NsiteHostLogic.head(status: status, reason: NsiteHostLogic.reason(status),
                                           contentType: type, contentLength: size)
            queue.async { [weak self] in
                c.send(content: head, completion: .contentProcessed { error in
                    guard error == nil, withBody else { try? handle.close(); c.cancel(); return }
                    self?.stream(handle, to: c)
                })
            }
        }
    }

    /// One chunk at a time: the next is read only once the last was sent.
    private func stream(_ handle: FileHandle, to c: NWConnection) {
        let piece = (try? handle.read(upToCount: Self.chunk)) ?? nil
        guard let piece, !piece.isEmpty else {
            try? handle.close()
            c.send(content: nil, contentContext: .finalMessage, isComplete: true,
                   completion: .contentProcessed { _ in c.cancel() })
            return
        }
        c.send(content: piece, completion: .contentProcessed { [weak self] error in
            guard error == nil, let self else { try? handle.close(); c.cancel(); return }
            self.queue.async { self.stream(handle, to: c) }
        })
    }
}
#endif
