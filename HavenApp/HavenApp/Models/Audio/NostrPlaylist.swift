import Foundation

/// A playlist or album set posted on Nostr: kind 34139, as gruuv and Sunami
/// write it (gruuv fit item 4, RESEARCH NV_GRUUV_FIT_2026_12_05). Its songs
/// are the ordered `a` tags that point at a song (36787 or 31337).
struct NostrPlaylist: Identifiable, Hashable {
    static let kind = 34139

    let eventId: String
    let pubkey: String
    let d: String
    let createdAt: Int
    let title: String
    let summary: String?
    let imageURL: URL?
    /// Song addresses (`kind:pubkey:d`), in the playlist's order.
    let refs: [String]
    /// Soft-deleted with a bare `["deleted"]` tag (gruuv).
    let deleted: Bool

    var address: String { "\(Self.kind):\(pubkey):\(d)" }
    var id: String { address }

    /// - Returns: nil without a `d`. A soft-deleted one parses (so it wins
    ///   over an older live copy in `latest`) even with no title or songs.
    static func parse(kind: Int, eventId: String, pubkey: String, createdAt: Int,
                      tags: [[String]], content: String) -> NostrPlaylist? {
        guard kind == Self.kind else { return nil }
        func first(_ name: String) -> String? {
            tags.first { $0.count >= 2 && $0[0] == name && !$0[1].trimmingCharacters(in: .whitespaces).isEmpty }?[1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let d = first("d") else { return nil }
        var refs: [String] = []
        for tag in tags where tag.count >= 2 && tag[0] == "a" {
            let parts = tag[1].trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 2).map(String.init)
            guard parts.count == 3, let k = Int(parts[0]), NostrTrack.kinds.contains(k),
                  parts[1].count == 64, !parts[2].isEmpty else { continue }
            let ref = "\(k):\(parts[1].lowercased()):\(parts[2])"
            if !refs.contains(ref) { refs.append(ref) }
        }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return NostrPlaylist(
            eventId: eventId, pubkey: pubkey.lowercased(), d: d, createdAt: createdAt,
            title: first("title") ?? first("name") ?? "",
            summary: first("description") ?? first("summary") ?? (text.isEmpty ? nil : text),
            imageURL: (first("image") ?? first("thumb")).flatMap { raw in
                URL(string: raw).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil ? $0 : nil }
            },
            refs: refs, deleted: tags.contains { $0.first == "deleted" })
    }

    /// The newest event for each address, minus soft-deleted ones and ones
    /// with no title or no songs; newest first.
    static func latest(_ lists: [NostrPlaylist]) -> [NostrPlaylist] {
        var byAddress: [String: NostrPlaylist] = [:]
        for list in lists {
            if let have = byAddress[list.address],
               have.createdAt > list.createdAt || (have.createdAt == list.createdAt && have.eventId < list.eventId) {
                continue
            }
            byAddress[list.address] = list
        }
        return byAddress.values.filter { !$0.deleted && !$0.title.isEmpty && !$0.refs.isEmpty }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.eventId < $1.eventId }
    }

    /// Its songs found in `tracks`, in the playlist's order.
    func songs(in tracks: [NostrTrack]) -> [NostrTrack] {
        let byAddress = Dictionary(tracks.map { ($0.address, $0) }, uniquingKeysWith: { a, _ in a })
        return refs.compactMap { byAddress[$0] }
    }

    /// Songs not in `tracks` yet: author → their `d`s, to ask relays for.
    func missing(from tracks: [NostrTrack]) -> [String: [String]] {
        let have = Set(tracks.map(\.address))
        var out: [String: [String]] = [:]
        for ref in refs where !have.contains(ref) {
            let parts = ref.split(separator: ":", maxSplits: 2).map(String.init)
            out[parts[1], default: []].append(parts[2])
        }
        return out
    }
}
