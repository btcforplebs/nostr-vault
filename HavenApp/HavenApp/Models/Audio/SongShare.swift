import Foundation

/// What a Nostr song (36787 / 31337) is shared as: its `naddr`, its
/// nostrvault.app link, and the note "Post about this" starts the composer
/// with. The live-stream twin is `LiveStreamShare`.
///
/// Kept free of SwiftUI so `MediaLogicTests` can compile it.
enum SongShare {
    /// Relay hints written into a song's naddr.
    static let maxHints = 3

    /// The song's `naddr`, with up to `maxHints` public relays as hints
    /// (this device's relay and LAN ones left out: nobody else can reach them).
    static func naddr(_ track: NostrTrack, relays: [String]) -> String? {
        naddr(address: track.address, relays: relays)
    }

    /// The same from a song's address, `kind:pubkey:d` (the player keeps only that).
    static func naddr(address: String, relays: [String]) -> String? {
        let parts = address.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let kind = Int(parts[0]), NostrTrack.kinds.contains(kind), !parts[2].isEmpty else { return nil }
        var seen = Set<String>()
        let hints = relays.filter { raw in
            guard let key = FeedOutboxPlan.normalizedKey(raw) else { return false }
            return seen.insert(key).inserted
        }
        return NostrWebLink.naddr(kind: kind, pubkey: parts[1], identifier: parts[2],
                                  relays: Array(hints.prefix(maxHints)))
    }

    /// https://nostrvault.app/thread/<naddr>, as a live stream shares.
    static func link(naddr: String) -> URL? {
        URL(string: "\(ProfileShareLink.site)/thread/\(naddr)")
    }

    /// "Title by Artist", then the song's `nostr:naddr1…` on its own line,
    /// which Nostr Vault draws as a playable card. The owner edits it
    /// before posting.
    static func noteText(title: String, artist: String?, naddr: String?) -> String {
        let name = artist.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let heading = name.map { "\(title) by \($0)" } ?? title
        guard let naddr else { return heading }
        return "\(heading)\n\nnostr:\(naddr)"
    }

    /// NIP-18 `q` tags for the songs a note's text embeds, repeats dropped:
    /// `["q", "36787:<pubkey>:<d>", relayHint]`.
    static func quoteTags(in content: String, relayHint: String = "") -> [[String]] {
        guard content.contains("naddr1") else { return [] }
        var seen = Set<String>()
        return QuoteReference.identifiers(in: content).compactMap { id in
            guard case .address(let coordinate)? = QuoteReference.target(ofBech32: id),
                  let parts = QuoteReference.parseCoordinate(coordinate),
                  NostrTrack.kinds.contains(parts.kind) else { return nil }
            let address = "\(parts.kind):\(parts.pubkey):\(parts.dTag)"
            guard seen.insert(address).inserted else { return nil }
            return ["q", address, relayHint]
        }
    }
}
