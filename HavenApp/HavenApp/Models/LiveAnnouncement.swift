import CryptoKit
import Foundation

/// A kind 30311 event as a relay sent it, its signature not checked yet. The
/// live lists hold `LiveStatusBook.Event`, and `checked()` is how one is made,
/// so nothing enters a list unchecked. What needs no signature (too old, or
/// already heard from another relay) is asked first: a check costs far more.
struct LiveAnnouncement: Codable, Equatable {
    static let kind = 30311

    let id: String
    let pubkey: String
    let createdAt: Int64
    let tags: [[String]]
    private let content: String
    private let sig: String

    init?(_ raw: [String: Any]) {
        guard raw["kind"] as? Int == Self.kind,
              let id = raw["id"] as? String, let pubkey = raw["pubkey"] as? String,
              let createdAt = raw["created_at"] as? Int64, let tags = raw["tags"] as? [[String]],
              let content = raw["content"] as? String, let sig = raw["sig"] as? String else { return nil }
        (self.id, self.pubkey, self.createdAt, self.tags) = (id, pubkey, createdAt, tags)
        (self.content, self.sig) = (content, sig)
    }

    /// The stream's address, or nil when it has no `d` tag.
    var address: String? { LiveStatusBook.address(pubkey: pubkey, tags: tags) }

    /// Too old to be on air, now or later (`LiveChat.isOnAir`).
    func isStale(at now: Int64) -> Bool { createdAt < now - LiveChat.staleAfterSeconds }

    /// The event, with who it shows as live. Nil when its id isn't the hash of
    /// its fields or its signature isn't its pubkey's.
    func checked() -> LiveStatusBook.Event? {
        guard LiveHost.isKey(pubkey), let key = LiveHost.bytes(hex: pubkey),
              let signature = LiveHost.bytes(hex: sig) else { return nil }
        let hash = Array(SHA256.hash(data: serialized))
        guard LiveHost.isKey(id), LiveHost.bytes(hex: id) == hash,
              SchnorrVerifier.isValid(signature: signature, message: hash, publicKey: key) else { return nil }
        return LiveStatusBook.Event(id: id, pubkey: pubkey, createdAt: createdAt, tags: tags,
                                    host: LiveHost.host(signer: pubkey, tags: tags))
    }

    /// The event for a list of streams by `people` (nil: by anyone), or nil:
    /// its signer or its live host must be one of them, and neither they nor
    /// the host it names may be blocked.
    func checked(by people: Set<String>?, blocked: Set<String>) -> LiveStatusBook.Event? {
        let named = LiveChat.hostPubkey(authorPubkey: pubkey, tags: tags)
        guard !blocked.contains(pubkey), !blocked.contains(named) else { return nil }
        // The live host is always one of these two.
        if let people, !people.contains(pubkey), !people.contains(named) { return nil }
        guard let event = checked(), people.map(event.isBy) ?? true else { return nil }
        return event
    }

    /// What the id is the hash of (NIP-01).
    private var serialized: [UInt8] {
        var out = Array("[0,".utf8)
        func text(_ s: String) {
            out.append(0x22)
            for c in s.utf8 {
                switch c {
                case 0x22: out += [0x5C, 0x22]
                case 0x5C: out += [0x5C, 0x5C]
                case 0x0A: out += Array(#"\n"#.utf8)
                case 0x0D: out += Array(#"\r"#.utf8)
                case 0x09: out += Array(#"\t"#.utf8)
                case 0x08: out += Array(#"\b"#.utf8)
                case 0x0C: out += Array(#"\f"#.utf8)
                case 0..<0x20: out += Array(String(format: "\\u%04x", c).utf8)
                default: out.append(c)
                }
            }
            out.append(0x22)
        }
        text(pubkey)
        out += Array(",\(createdAt),\(Self.kind),[".utf8)
        for (i, tag) in tags.enumerated() {
            out += Array((i > 0 ? ",[" : "[").utf8)
            for (j, term) in tag.enumerated() {
                if j > 0 { out.append(0x2C) }
                text(term)
            }
            out.append(0x5D)
        }
        out += Array("],".utf8)
        text(content)
        out.append(0x5D)
        return out
    }
}
