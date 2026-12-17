import Foundation

/// Closes the DNS-rebinding gap in link previews (Tron's A1, release check
/// 2026-12-09). `PrivateHostGuard.resolvesPublic` looks the name up, then
/// URLSession looks it up again to connect, so a DNS server answering public
/// first and private second (TTL 0) could reach loopback or the LAN. URLSession
/// can't be told which address to dial without breaking TLS/SNI, so this checks
/// the address it actually connected to, from the task's metrics, and the
/// caller drops the response unless every peer was public. Fails closed: no
/// metrics, or a network transaction with no address, counts as private.
/// A proxied transaction is allowed: the proxy dialled the name, not us.
///
/// Also refuses a redirect to a host a preview may not contact. Use one
/// instance per request. Android twin: UrlSafety.kt should do the same.
final class PeerCheckingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var peers: [PrivateHostGuard.Peer]?

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, PrivateHostGuard.allows(url),
              let host = url.host, PrivateHostGuard.resolvesPublic(host) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didFinishCollecting metrics: URLSessionTaskMetrics) {
        let seen = metrics.transactionMetrics
            .filter { $0.resourceFetchType != .localCache }
            .map { PrivateHostGuard.Peer(address: $0.remoteAddress, viaProxy: $0.isProxyConnection) }
        lock.withLock { peers = seen }
    }

    /// Waits until the metrics arrive, at most `timeout` seconds. A streamed
    /// read (`session.bytes`) returns at the headers, but metrics come only
    /// when the task ends, so a caller reads, cancels the task, then waits
    /// here before `peersWerePublic` (which is false until they arrive).
    /// Returns whether they arrived.
    @discardableResult
    func waitForPeers(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while collectedPeers == nil {
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    /// What the metrics reported, nil until they arrive. For tests.
    var collectedPeers: [PrivateHostGuard.Peer]? { lock.withLock { peers } }

    /// True only when metrics arrived and every peer the task talked to was public.
    var peersWerePublic: Bool {
        lock.withLock { peers.map(PrivateHostGuard.allPublic) ?? false }
    }
}

extension PrivateHostGuard {
    struct Peer: Equatable {
        let address: String?
        let viaProxy: Bool
    }

    /// True when there is at least one peer and each is a proxy or a public
    /// IP literal. A missing or unparsable address is refused.
    static func allPublic(_ peers: [Peer]) -> Bool {
        guard !peers.isEmpty else { return false }
        return peers.allSatisfy { peer in
            if peer.viaProxy { return true }
            guard let raw = peer.address?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
            guard let bytes = ipv4Bytes(raw) ?? ipv6Bytes(raw) else { return false }
            return !isInternal(bytes)
        }
    }
}
