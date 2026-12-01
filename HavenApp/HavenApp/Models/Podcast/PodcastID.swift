import CryptoKit
import Foundation

/// A podcast show, episode or publisher as NIP-73 names it, so a note, a
/// like, a zap or a NIP-22 comment can point at it with `i`/`k` tags.
///
/// - Show: `["i","podcast:guid:<feed guid>",hint]` + `["k","podcast:guid"]`
/// - Episode: `["i","podcast:item:guid:<item guid>",hint]` + `["k","podcast:item:guid"]`
/// - Publisher: `["i","podcast:publisher:guid:<guid>",hint]` + `["k","podcast:publisher:guid"]`
///
/// GUIDs are opaque strings compared exactly: item GUIDs are often URLs, not
/// UUIDs (`podcast:item:guid:https://bowlafterbowl.com/episodes/episode-468/`).
/// Spec: https://github.com/nostr-protocol/nips/blob/master/73.md
enum PodcastID: Hashable, Codable, Sendable {
    case show(String)
    case episode(String)
    case publisher(String)

    static let showPrefix = "podcast:guid:"
    static let episodePrefix = "podcast:item:guid:"
    static let publisherPrefix = "podcast:publisher:guid:"

    /// The GUID itself, without the NIP-73 prefix.
    var guid: String {
        switch self {
        case .show(let g), .episode(let g), .publisher(let g): return g
        }
    }

    /// The `k` tag value for this kind of ID.
    var kind: String {
        switch self {
        case .show: return "podcast:guid"
        case .episode: return "podcast:item:guid"
        case .publisher: return "podcast:publisher:guid"
        }
    }

    /// The `i` tag value: the prefix and the GUID.
    var value: String {
        switch self {
        case .show(let g): return Self.showPrefix + g
        case .episode(let g): return Self.episodePrefix + g
        case .publisher(let g): return Self.publisherPrefix + g
        }
    }

    /// The `i` and `k` tags for an event about this item. `hint` is a URL a
    /// client may open, such as the episode's web page.
    func tags(hint: String? = nil) -> [[String]] {
        var i = ["i", value]
        if let hint, !hint.isEmpty { i.append(hint) }
        return [i, ["k", kind]]
    }

    /// The NIP-22 root tags (`I`/`K`) for a top-level comment on this item.
    func rootTags(hint: String? = nil) -> [[String]] {
        tags(hint: hint).map { tag in
            var t = tag
            t[0] = t[0].uppercased()
            return t
        }
    }

    /// Reads an `i` tag value. Longest prefix first, because
    /// `podcast:guid:` is not a prefix of the item form but a careless
    /// order would still be fragile. An empty GUID is not an ID.
    init?(value: String) {
        let pairs: [(String, (String) -> PodcastID)] = [
            (Self.episodePrefix, PodcastID.episode),
            (Self.publisherPrefix, PodcastID.publisher),
            (Self.showPrefix, PodcastID.show),
        ]
        for (prefix, make) in pairs where value.hasPrefix(prefix) {
            let guid = String(value.dropFirst(prefix.count))
            guard !guid.isEmpty else { return nil }
            self = make(guid)
            return
        }
        return nil
    }

    /// Every podcast ID in an event's lowercase `i` tags, with each tag's
    /// URL hint, in tag order and without repeats.
    static func all(inTags tags: [[String]]) -> [(id: PodcastID, hint: String?)] {
        var seen = Set<PodcastID>()
        var out: [(id: PodcastID, hint: String?)] = []
        for tag in tags where tag.count >= 2 && tag[0] == "i" {
            guard let id = PodcastID(value: tag[1]), seen.insert(id).inserted else { continue }
            let hint = tag.count >= 3 && !tag[2].isEmpty ? tag[2] : nil
            out.append((id, hint))
        }
        return out
    }
}

// MARK: - Feed GUID from a feed URL

extension PodcastID {
    /// The podcast namespace's UUIDv5 namespace for feed GUIDs.
    /// https://github.com/Podcastindex-org/podcast-namespace/blob/main/docs/tags/guid.md
    static let feedGUIDNamespace = UUID(uuidString: "ead4c236-bf58-58c6-a2c6-a6b28d128cb6")!

    /// The GUID a feed has when it carries no `<podcast:guid>`: a UUIDv5 of
    /// the feed URL with its scheme and trailing slashes taken off, as the
    /// namespace defines. Lowercase, as the spec's examples are.
    static func feedGUID(forFeedURL url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "://") { s = String(s[range.upperBound...]) }
        while s.hasSuffix("/") { s.removeLast() }
        return uuidV5(namespace: feedGUIDNamespace, name: s).uuidString.lowercased()
    }

    /// RFC 4122 §4.3 name-based UUID, SHA-1 flavour.
    static func uuidV5(namespace: UUID, name: String) -> UUID {
        let ns = namespace.uuid
        var bytes = Data([ns.0, ns.1, ns.2, ns.3, ns.4, ns.5, ns.6, ns.7,
                          ns.8, ns.9, ns.10, ns.11, ns.12, ns.13, ns.14, ns.15])
        bytes.append(Data(name.utf8))
        var h = Array(Insecure.SHA1.hash(data: bytes).prefix(16))
        h[6] = (h[6] & 0x0F) | 0x50
        h[8] = (h[8] & 0x3F) | 0x80
        return UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7],
                           h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
    }
}
