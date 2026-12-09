import Foundation

/// Which hosts a link preview may contact: public ones only.
///
/// The app runs its own relay and media server on `localhost` (and trusts
/// their self-signed certificates), and the device sits on a home network. A
/// preview is fetched for any link in any note, so without this a note
/// carrying `http://127.0.0.1:<port>/…` or `http://192.168.1.1/…` — or a
/// public page that redirects there — would make the device call it.
///
/// `allows(_:)` is the name check, done before any request. The service also
/// resolves the name and runs `isInternal` on every address, so a public name
/// pointing at a private address is refused too. Fails closed.
/// Android: UrlSafety.kt.
enum PrivateHostGuard {
    /// Names that only mean something on this device or this network.
    private static let blockedSuffixes = [".localhost", ".local", ".lan", ".home.arpa", ".internal", ".fips"]

    /// True when `url` is http(s) and its host is not loopback, LAN,
    /// link-local or a local-only name. IP literals are classified here;
    /// other names still need `isInternal` on what they resolve to.
    static func allows(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let raw = url.host, !raw.isEmpty else { return false }
        let host = raw.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.isEmpty || host == "localhost" { return false }
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) { return false }
        if let v4 = ipv4Bytes(host) { return !isInternal(v4) }
        if host.contains(":") {
            guard let v6 = ipv6Bytes(host) else { return false }
            return !isInternal(v6)
        }
        // A single-label name ("router", "nas") resolves through the LAN's
        // search domain.
        if !host.contains(".") { return false }
        return true
    }

    /// True for a 4- or 16-byte address that is not on the public internet.
    static func isInternal(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 {
            let a = bytes[0], b = bytes[1]
            return a == 0 || a == 10 || a == 127 || a >= 224
                || (a == 100 && (64...127).contains(b))   // carrier-grade NAT
                || (a == 169 && b == 254)                 // link-local
                || (a == 172 && (16...31).contains(b))
                || (a == 192 && b == 168)
                || (a == 192 && b == 0 && bytes[2] == 0)  // IETF protocol assignments
                || (a == 198 && (18...19).contains(b))    // benchmarking
        }
        guard bytes.count == 16 else { return true }
        // ::/96 IPv4-compatible (also covers :: and ::1): ::7f00:1 is 127.0.0.1.
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return true }
        if bytes[0] & 0xFE == 0xFC { return true }                                // fc00::/7
        if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 { return true }            // fe80::/10
        if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0xC0 { return true }            // fec0::/10 site-local
        if bytes[0] == 0xFF { return true }                                       // multicast
        // Forms that carry or tunnel to an IPv4 address are refused whole, the
        // same as web (relay-gate.js): 2002::/16 6to4, 2001::/32 Teredo (its
        // client address is the low 32 bits, inverted), ::ffff:0:0:0/96 SIIT,
        // 64:ff9b:1::/48 local-use NAT64; 2001:db8::/32 is documentation.
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return true }
        if bytes[0..<4] == [0x20, 0x01, 0x00, 0x00] { return true }
        if bytes[0..<4] == [0x20, 0x01, 0x0D, 0xB8] { return true }
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 { return true }
        if bytes[0..<6] == [0x00, 0x64, 0xFF, 0x9B, 0x00, 0x01] { return true }
        // ::ffff:a.b.c.d and the NAT64 prefix carry an IPv4 address.
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return isInternal(Array(bytes[12..<16]))
        }
        if bytes[0..<12] == [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] {
            return isInternal(Array(bytes[12..<16]))
        }
        return false
    }

    /// Resolves `host` and returns true only when every address is public.
    /// Blocking; call it off the main thread. False when it does not resolve.
    static func resolvesPublic(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return false }
        defer { freeaddrinfo(first) }
        var any = false
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let info = node {
            defer { node = info.pointee.ai_next }
            guard let sa = info.pointee.ai_addr else { continue }
            let bytes: [UInt8]
            switch Int32(sa.pointee.sa_family) {
            case AF_INET:
                var a = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                bytes = withUnsafeBytes(of: &a) { Array($0) }
            case AF_INET6:
                var a = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                bytes = withUnsafeBytes(of: &a) { Array($0) }
            default:
                continue
            }
            if isInternal(bytes) { return false }
            any = true
        }
        return any
    }

    static func ipv4Bytes(_ host: String) -> [UInt8]? {
        var addr = in_addr()
        // inet_pton takes only dotted-quad. Short forms such as "127.1" pass
        // the name check, but `resolvesPublic` refuses them: getaddrinfo reads
        // them as 127.0.0.1.
        guard inet_pton(AF_INET, host, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func ipv6Bytes(_ host: String) -> [UInt8]? {
        var addr = in6_addr()
        let bare = host.split(separator: "%").first.map(String.init) ?? host
        guard inet_pton(AF_INET6, bare, &addr) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }
}
