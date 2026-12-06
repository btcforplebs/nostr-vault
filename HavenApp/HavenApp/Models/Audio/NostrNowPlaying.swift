import Foundation

/// What someone is listening to right now: a NIP-38 status, kind 30315 with
/// `d` "music" (gruuv, Amethyst, and our own Share Portal write it; gruuv fit
/// item 5, RESEARCH NV_GRUUV_FIT_2026_12_05).
struct NostrNowPlaying: Identifiable, Hashable {
    static let kind = 30315
    /// How far back the Music tab asks.
    static let window = 6 * 3600
    /// A status with no `expiration` counts as over after this long.
    static let staleAfter = 2 * 3600

    let eventId: String
    let pubkey: String
    let createdAt: Int
    /// "Song - Artist", as the client wrote it.
    let text: String
    let expiration: Int?
    /// Where the song is (`r` tag), when there is one.
    let link: URL?

    var id: String { pubkey }

    /// - Returns: nil unless it is a music status (an empty one clears it, so
    ///   it still parses: the newest status per person decides).
    static func parse(kind: Int, eventId: String, pubkey: String, createdAt: Int,
                      tags: [[String]], content: String) -> NostrNowPlaying? {
        guard kind == Self.kind,
              tags.contains(where: { $0.count >= 2 && $0[0] == "d" && $0[1] == "music" }) else { return nil }
        func first(_ name: String) -> String? {
            tags.first { $0.count >= 2 && $0[0] == name && !$0[1].trimmingCharacters(in: .whitespaces).isEmpty }?[1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return NostrNowPlaying(
            eventId: eventId, pubkey: pubkey.lowercased(), createdAt: createdAt,
            text: content.trimmingCharacters(in: .whitespacesAndNewlines),
            expiration: first("expiration").flatMap { Int($0) },
            link: first("r").flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil })
    }

    /// Each person's newest status, kept only while it is playing: not
    /// expired, not cleared (empty), and no older than `staleAfter` when it
    /// has no expiration. Newest first.
    static func current(_ statuses: [NostrNowPlaying], now: Int) -> [NostrNowPlaying] {
        var byPerson: [String: NostrNowPlaying] = [:]
        for status in statuses {
            if let have = byPerson[status.pubkey],
               have.createdAt > status.createdAt || (have.createdAt == status.createdAt && have.eventId < status.eventId) {
                continue
            }
            byPerson[status.pubkey] = status
        }
        return byPerson.values.filter { status in
            guard !status.text.isEmpty else { return false }
            if let expiration = status.expiration { return expiration > now }
            return now - status.createdAt <= staleAfter
        }
        .sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.eventId < $1.eventId }
    }
}
