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
        /// Place on its album, from 1. Written as `track_number`.
        var trackNumber: Int? = nil
        /// NIP-57 split tags from `SongZapSplit.tags`; empty = the signer gets it all.
        var zapTags: [[String]] = []
    }

    /// What the publish form sets. Everything else on a song is kept on edit.
    struct Fields: Equatable, Sendable {
        var title: String
        var artist: String? = nil
        var album: String? = nil
        var image: String? = nil
        var genres: [String] = []
        var notes: String = ""
        var trackNumber: Int? = nil
        /// Split tags to write; nil keeps the song's own (the Album form doesn't edit splits).
        var zapTags: [[String]]? = nil
    }

    /// The tag names `Fields` writes. An edit replaces only these.
    static let fieldTags: Set<String> = ["title", "artist", "album", "image", "t", "alt", "track_number", "zap"]

    static func newD() -> String { UUID().uuidString.lowercased() }

    static func song(_ s: Song) -> AudioEventTemplate {
        var tags: [[String]] = [["d", s.d]]
        var audioTags: [[String]] = []
        if let url = s.audio.primary { audioTags.append(["url", url]) }
        if !s.audio.imeta.isEmpty { audioTags.append(s.audio.imeta) }
        for f in s.audio.fallbacks { audioTags.append(["fallback", f]) }
        if let d = s.audio.duration { audioTags.append(["duration", String(d)]) }
        let fields = Fields(title: s.title, artist: s.artist, album: s.album, image: s.image, genres: s.genres,
                            notes: s.notes, trackNumber: s.trackNumber, zapTags: s.zapTags)
        tags += fieldTagList(fields, keeping: audioTags)
        return AudioEventTemplate(kind: kind, content: s.notes, tags: tags)
    }

    /// An edit of a song already out: same `d` (so it replaces it), same
    /// audio and any tags we don't write (another app's), new fields.
    static func edited(tags original: [[String]], fields: Fields) -> AudioEventTemplate {
        let kept = original.filter { tag in
            guard let name = tag.first else { return false }
            if name == "zap" { return fields.zapTags == nil }
            return !fieldTags.contains(name)
        }
        let d = kept.filter { $0.first == "d" }
        let rest = kept.filter { $0.first != "d" }
        return AudioEventTemplate(kind: kind, content: fields.notes, tags: d + fieldTagList(fields, keeping: rest))
    }

    /// title, artist, album, image, then `middle` (audio), then track
    /// number, genres and alt: the order `song` has always written.
    private static func fieldTagList(_ f: Fields, keeping middle: [[String]]) -> [[String]] {
        var tags: [[String]] = [["title", f.title]]
        if let a = f.artist, !a.isEmpty { tags.append(["artist", a]) }
        if let a = f.album, !a.isEmpty { tags.append(["album", a]) }
        if let i = f.image, !i.isEmpty { tags.append(["image", i]) }
        tags += middle
        if let n = f.trackNumber, n > 0 { tags.append(["track_number", String(n)]) }
        for g in f.genres where !g.isEmpty { tags.append(["t", g.lowercased()]) }
        tags += (f.zapTags ?? []).filter { $0.first == "zap" && $0.count >= 2 }
        tags.append(["alt", alt(title: f.title, artist: f.artist)])
        return tags
    }

    static func alt(title: String, artist: String?) -> String {
        let by = artist.flatMap { $0.isEmpty ? nil : " by \($0)" } ?? ""
        return "Song: \(title)\(by)"
    }
}
