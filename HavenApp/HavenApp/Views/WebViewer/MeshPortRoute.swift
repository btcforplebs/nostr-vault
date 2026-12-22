import CryptoKit
import Foundation

/// How the mesh browser reaches a `.fips` site through FIPS Node's tunnel:
/// to the site's own fd address, on any port.
///
/// The name is looked up once through the system (FIPS Node's DNS answers
/// `.fips`, and the lookup tells the node which key it is routing to), the
/// answer must be the fd address the npub itself derives, and the request
/// then goes to that literal address with the site's name in `Host`. A
/// hostname load left the route to iOS, which labels it with the default
/// interface (cellular on a phone) and may hand plain HTTP to Private
/// Relay; an fd literal can only take the tunnel's fd00::/8 route.
enum MeshPortRoute {
    /// A lookup that hasn't answered by then has failed.
    static let lookupTimeout: TimeInterval = 10

    /// The npub's fd address when the lookup answered it, else nil: an
    /// answer of any other address (a resolver that isn't FIPS Node's) is
    /// never dialed.
    static func verifiedAddress(npub: String, answers: [String]) -> String? {
        guard let own = fipsAddress(npub: npub) else { return nil }
        return answers.contains(own) ? own : nil
    }

    /// The fd address FIPS derives for an npub: fd, then the first 15 bytes
    /// of SHA-256(the 32-byte x-only key), as upstream FipsAddress::from_node_addr
    /// (release/v3.5: FipsNodeRouteLogic.fipsAddress). Nil for anything not an npub.
    static func fipsAddress(npub: String) -> String? {
        guard Bech32.hasValidChecksum(npub), let decoded = Bech32.decode(npub),
              decoded.hrp == "npub", decoded.data.count == 32 else { return nil }
        let digest = Array(SHA256.hash(data: decoded.data))
        var a = in6_addr()
        withUnsafeMutableBytes(of: &a) { raw in
            raw[0] = 0xfd
            for i in 0..<15 { raw[i + 1] = digest[i] }
        }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &a, &text, socklen_t(text.count)) != nil else { return nil }
        return String(cString: text)
    }

    /// `nvfips://<npub>:<port>/a?b#c` → `http://[<address>]:<port>/a?b`, the
    /// fragment left in the page. Port 80 is left out. Nil for
    /// a URL that is not a viewer URL, and for an address that is not a FIPS one.
    static func requestURL(forViewer url: URL, address: String) -> URL? {
        guard FipsURL.npub(inViewer: url) != nil, FipsURL.isFipsAddress(address),
              !address.contains("%"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "http"
        parts.host = nil
        parts.percentEncodedHost = "[\(address)]"
        parts.port = FipsURL.port(inViewer: url) == FipsURL.meshPort ? nil : url.port
        parts.fragment = nil
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.url
    }

    /// The IPv6 answers the system gives for `<npub>.fips`, as text; empty
    /// when the lookup fails or takes longer than `lookupTimeout`.
    static func lookUp(npub: String) async -> [String] {
        await withTaskGroup(of: [String]?.self) { group in
            group.addTask { await Task.detached { addresses(host: "\(npub).fips") }.value }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(lookupTimeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    private static func addresses(host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET6
        hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &first) == 0, let first else { return [] }
        defer { freeaddrinfo(first) }
        var out: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let addr = entry.pointee.ai_addr, addr.pointee.sa_family == UInt8(AF_INET6) else { continue }
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                var a = sin6.pointee.sin6_addr
                _ = inet_ntop(AF_INET6, &a, &text, socklen_t(text.count))
            }
            out.append(String(cString: text))
        }
        return out
    }
}
