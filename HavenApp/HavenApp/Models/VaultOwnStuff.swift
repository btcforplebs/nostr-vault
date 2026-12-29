import Foundation

/// What the Vault's search covers (Logen 2026-12-02): only your own stuff,
/// meaning what you wrote (posts and replies) plus the notes you reposted,
/// liked or bookmarked. Pure, so MediaLogicTests compiles this same file.
/// Every account signed in on this device counts (Logen 2026-12-25).
/// The loading is `VaultOwnStuffLoader`.
enum VaultOwnStuff {
    /// Your reposts (NIP-18: 6, and 16 for other kinds) and likes (NIP-25: 7).
    static let pointerKinds = [6, 16, 7]

    /// The note a repost or like points at: its last `e` tag (NIP-25 puts
    /// the reacted-to note last; a repost has one).
    static func targetID(tags: [[String]]) -> String? {
        tags.last { $0.count >= 2 && $0[0] == "e" && $0[1].count == 64 }?[1].lowercased()
    }

    /// A reposted note carried whole in the repost's content (NIP-18 asks
    /// for it), so it needs no second read. nil when the content is empty,
    /// not an event, or has no id.
    struct Embedded: Equatable {
        let id: String
        let pubkey: String
        let createdAt: Int64
        let kind: Int
        let tags: [[String]]
        let content: String
    }

    static func embedded(inRepost content: String) -> Embedded? {
        guard content.first == "{", let data = content.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = json["id"] as? String, id.count == 64,
              let pubkey = json["pubkey"] as? String,
              let kind = json["kind"] as? Int,
              let text = json["content"] as? String else { return nil }
        let createdAt = (json["created_at"] as? NSNumber)?.int64Value ?? 0
        let tags = (json["tags"] as? [[Any]])?.map { $0.compactMap { $0 as? String } } ?? []
        return Embedded(id: id.lowercased(), pubkey: pubkey.lowercased(), createdAt: createdAt,
                        kind: kind, tags: tags, content: text)
    }
}
