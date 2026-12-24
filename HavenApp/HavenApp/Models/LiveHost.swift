import CryptoKit
import Foundation

/// Who a live stream (NIP-53 kind 30311) shows as live. Its `p` tag marked
/// Host is written by whoever signs the event, so the person named there
/// (`LiveChat.hostPubkey`) counts only when one of these holds:
///   (a) they signed the event themselves,
///   (b) a streaming service in `services` signed it,
///   (c) the tag carries their NIP-53 proof.
/// Otherwise the stream is its signer's. The same rule, and the same test
/// cases, as the web (`web-vault/src/readers/live-host.js`) and Android.
enum LiveHost {
    /// The keys streaming services sign their streamers' events with, each
    /// from the service's own /.well-known/nostr.json (NIP-05) and seen on its
    /// streams.
    static let services: [String: String] = [
        "cf45a6ba1363ad7ed213a078e710d24115ae721c9b47bd1ebf4458eaefb4c2a5": "zap.stream", // _@zap.stream
        "85df822a86599ffbe8143db1e1e1bf2d162fa60fc685c65515963e67cfd7499f": "shosho.live", // shobot@shosho.live
        "849317bd734111b02d36091af6611ffb55b85a12364a9849bc14d41c6012f95d": "streamroad.money", // _@streamroad.money
        "d3495bbc01ac822936ee78943d0db59768278cf834f63d6a356f85823f7121ff": "letsfo.com", // s1@letsfo.com
    ]
    /// Guests' proofs checked per event: anyone can write a long list.
    static let maxGuestProofs = 10

    /// The live host of an event whose own signature is good.
    static func host(signer: String, tags: [[String]]) -> String {
        guard let tag = LiveChat.hostTag(tags), tag[1] != signer, isKey(tag[1]) else { return signer }
        return services[signer] != nil || isProven(tag, signer: signer, tags: tags) ? tag[1] : signer
    }

    /// Of `people` the event names (a speaker, a second host), the ones who
    /// gave their proof.
    static func provenGuests(_ people: [String], signer: String, tags: [[String]]) -> Set<String> {
        let claims = people.compactMap { person in
            tags.first { $0.count >= 5 && $0[0] == "p" && $0[1] == person && !$0[4].isEmpty }
        }
        return Set(claims.prefix(maxGuestProofs).filter { isProven($0, signer: signer, tags: tags) }.map { $0[1] })
    }

    /// A NIP-53 proof: the 5th term of the person's `p` tag, their signature
    /// over the SHA-256 of the stream's address, the d tag exactly as written.
    private static func isProven(_ tag: [String], signer: String, tags: [[String]]) -> Bool {
        guard tag.count >= 5, isKey(tag[1]), let key = bytes(hex: tag[1]),
              let proof = bytes(hex: tag[4]), proof.count == 64,
              let d = tags.first(where: { $0.count >= 2 && $0[0] == "d" })?[1] else { return false }
        let address = LiveChat.address(authorPubkey: signer, identifier: d)
        return SchnorrVerifier.isValid(signature: proof, message: Array(SHA256.hash(data: Array(address.utf8))),
                                       publicKey: key)
    }

    /// 64 small hex digits. (`Character.isHexDigit` also takes full-width ones.)
    static func isKey(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Hex digits in either case, or nil.
    static func bytes(hex: String) -> [UInt8]? {
        var out: [UInt8] = [], high: UInt8?
        for c in hex.utf8 {
            let digit: UInt8
            switch c {
            case 48...57: digit = c - 48
            case 65...70: digit = c - 55
            case 97...102: digit = c - 87
            default: return nil
            }
            if let h = high { out.append(h << 4 | digit); high = nil } else { high = digit }
        }
        return high == nil ? out : nil
    }
}
