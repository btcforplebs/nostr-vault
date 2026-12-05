import Foundation

/// A song as kind 36787 under the owner's own npub (F4 design §1c, call 5).
/// The tags are the ones our Music tab reads (`NostrTrack.parse`), which is
/// what Wavlake, gruuv and others write; there is no merged NIP. An edit is
/// a re-publish with the same `d`. Android twin
/// `data/audio/MusicTrackBuilder.kt`.
enum MusicTrackBuilder {
    static let kind = 36787

    struct Song: Equatable, Sendable {
        /// Kept across edits.
        var d: String
        var title: String
        var artist: String?
        var album: String?
        var image: String?
        var audio: PublishedAudio
        var genres: [String] = []
        /// Lyrics or notes.
        var notes: String = ""
    }

    static func newD() -> String { UUID().uuidString.lowercased() }

    static func song(_ s: Song) -> AudioEventTemplate {
        var tags: [[String]] = [["d", s.d], ["title", s.title]]
        if let a = s.artist, !a.isEmpty { tags.append(["artist", a]) }
        if let a = s.album, !a.isEmpty { tags.append(["album", a]) }
        if let i = s.image, !i.isEmpty { tags.append(["image", i]) }
        if let url = s.audio.primary { tags.append(["url", url]) }
        if !s.audio.imeta.isEmpty { tags.append(s.audio.imeta) }
        for f in s.audio.fallbacks { tags.append(["fallback", f]) }
        if let d = s.audio.duration { tags.append(["duration", String(d)]) }
        for g in s.genres where !g.isEmpty { tags.append(["t", g.lowercased()]) }
        let by = s.artist.flatMap { $0.isEmpty ? nil : " by \($0)" } ?? ""
        tags.append(["alt", "Song: \(s.title)\(by)"])
        return AudioEventTemplate(kind: kind, content: s.notes, tags: tags)
    }
}
