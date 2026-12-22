import Foundation

/// A FIPSWC link: NIP-47 wallet connect over the FIPS mesh, with no relay
/// (PLANS/FIPSWC_SPEC_2026_12_18.md §2.1; Zeus fork `docs/FIPSWC.md`).
///
///     nostr+fipswc://<wallet pubkey>?fips=<zeus node npub>&fips_port=<port>&secret=<64 hex>[&lud16=<addr>]
///
/// The parse rules are Zeus's `parseFipswcLink` byte for byte: keys are
/// case-insensitive, a repeated or broken `fips` / `fips_port` / `secret` /
/// `lud16` refuses the whole link, and a `relay=` part is ignored. Nostr Vault
/// never opens a relay for this link, under any failure (§2.7).
/// Pure, so MediaLogicTests runs it as it is.
struct FipswcLink: Equatable {
    static let scheme = "nostr+fipswc"
    /// Zeus listens here first (none is reserved on the node).
    static let defaultPort: UInt16 = 4847
    /// The node's listen range (fips-apple `BRIDGE_CONTRACT.md`).
    static let portRange: ClosedRange<Int> = 1024...16383

    let walletPubkey: String
    /// Zeus's FIPS Node npub (not the wallet key).
    let fipsNode: String
    let fipsPort: UInt16
    let secret: String
    let lud16: String?

    /// The link starts with `nostr+fipswc:` (any case). True for a broken one
    /// too, so a broken FIPSWC link fails as one and never as relay NWC.
    static func names(_ uri: String) -> Bool {
        uri.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(scheme + ":")
    }

    /// The link, or nil when any part is missing, repeated or malformed.
    static func parse(_ raw: String) -> FipswcLink? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = scheme + "://"
        guard text.lowercased().hasPrefix(prefix) else { return nil }
        let rest = text.dropFirst(prefix.count)
        guard !rest.contains("#"), let q = rest.firstIndex(of: "?") else { return nil }
        var head = String(rest[..<q])
        if head.hasSuffix("/") { head.removeLast() }
        guard !head.isEmpty, !head.contains("/") else { return nil }
        let wallet = head.lowercased()
        guard isHex64(wallet) else { return nil }

        var seen: [String: String] = [:]
        for part in rest[rest.index(after: q)...].split(separator: "&", omittingEmptySubsequences: true) {
            guard let eq = part.firstIndex(of: "="), eq != part.startIndex else { return nil }
            let key = part[..<eq].lowercased()
            guard let value = String(part[part.index(after: eq)...]).removingPercentEncoding else { return nil }
            guard ["fips", "fips_port", "secret", "lud16"].contains(key) else { continue }
            guard seen[key] == nil else { return nil }
            seen[key] = value
        }
        let node = (seen["fips"] ?? "").lowercased()
        let secret = (seen["secret"] ?? "").lowercased()
        let portText = seen["fips_port"] ?? ""
        guard isNpub(node), isHex64(secret),
              (1...5).contains(portText.count), portText.allSatisfy({ ("0"..."9").contains($0) }),
              let port = Int(portText), portRange.contains(port) else { return nil }
        let lud16 = seen["lud16"].flatMap { $0.isEmpty ? nil : $0 }
        return FipswcLink(walletPubkey: wallet, fipsNode: node, fipsPort: UInt16(port), secret: secret, lud16: lud16)
    }

    // MARK: - Waking Zeus (flow A)

    /// Where Zeus sends the person back once it has answered.
    static let returnURL = "nostrvault://wallet"

    /// `zeusln://fipswc?return=nostrvault%3A%2F%2Fwallet`: Zeus comes to the
    /// front (or cold-starts), answers the waiting request over the mesh,
    /// then opens `return` (Zeus allows only `nostrvault`). The link carries
    /// no secret and no key.
    static var wakeURL: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let ret = returnURL.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return "zeusln://fipswc?return=\(ret)"
    }

    // MARK: - Checks

    static func isHex64(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// `npub1` and 58 bech32 characters (Zeus's NPUB rule).
    static func isNpub(_ s: String) -> Bool {
        let charset = Set("023456789acdefghjklmnpqrstuvwxyz")
        return s.count == 63 && s.hasPrefix("npub1") && s.dropFirst(5).allSatisfy { charset.contains($0) }
    }
}
