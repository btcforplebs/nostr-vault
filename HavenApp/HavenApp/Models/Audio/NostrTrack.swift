import Foundation

/// A song posted on Nostr (Audio plan B3): kind 36787 (the music-track kind
/// Wavlake, gruuv, sunami, nostria and Amethyst write) or a zapstr-style
/// 31337 that carries an audio link. Kind 1808 is left out: it is mostly
/// voice notes now (Nosis "Audio Note"), not songs (live sample 2026-12-01).
struct NostrTrack: Identifiable, Hashable {
    static let kinds = [36787, 31337]

    let eventId: String
    let kind: Int
    let pubkey: String
    let d: String
    let createdAt: Int
    let title: String
    let artist: String?
    let album: String?
    let audioURL: URL
    /// Other copies of the same file (BUD-01 `fallback` tags, imeta urls).
    let fallbacks: [URL]
    let artworkURL: URL?
    /// Seconds.
    let duration: Int?
    /// The Wavlake track id when Wavlake posted it (its `d` is the track UUID),
    /// so the same song from Wavlake's catalog shows once.
    let wavlakeID: String?
    /// A paywalled Wavlake song: `audioURL` is its 40 s preview.
    let isPreview: Bool
    /// Where the full song lives, for a preview.
    let pageURL: URL?
    /// Place on its album (`track_number`), when the song says.
    var trackNumber: Int? = nil
    /// Disc of its album (`disc_number`), when the song says.
    var discNumber: Int? = nil
    /// Soft-deleted: gruuv re-publishes a song with a bare `["deleted"]` tag.
    /// Kept through `latest` so the newest version of the address wins over an
    /// older live copy on another relay, then dropped.
    var deleted = false
    /// Genres (`t` tags) and the event's text (lyrics or notes), for editing your own.
    var genres: [String] = []
    var notes: String = ""
    /// NIP-57 split tags (`["zap", pubkey, relay, weight]`), read by `SongZapSplit`.
    var zapTags: [[String]] = []

    /// `kind:pubkey:d`, the address comments and zaps point at.
    var address: String { "\(kind):\(pubkey):\(d)" }
    var id: String { address }

    /// - Returns: nil for anything that is not a playable song: no `d`, no
    ///   http(s) audio link, or a 31337 reused for something else.
    static func parse(kind: Int, eventId: String, pubkey: String, createdAt: Int,
                      tags: [[String]], content: String) -> NostrTrack? {
        guard kinds.contains(kind) else { return nil }
        func first(_ name: String) -> String? {
            tags.first { $0.count >= 2 && $0[0] == name && !$0[1].trimmingCharacters(in: .whitespaces).isEmpty }?[1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let d = first("d") else { return nil }
        var links: [URL] = []
        func add(_ raw: String?) {
            guard let raw, let url = webURL(raw), !links.contains(url) else { return }
            links.append(url)
        }
        add(first("url"))
        add(first("media"))
        for tag in tags where tag.first == "imeta" {
            let fields = imetaFields(tag)
            guard let url = fields["url"] else { continue }
            if let mime = fields["m"], mime.hasPrefix("audio/") { add(url) }
            else if fields["m"] == nil, isAudioPath(url) { add(url) }
        }
        for tag in tags where tag.count >= 2 && tag[0] == "fallback" { add(tag[1]) }
        // The first link must be audio: an image-only 31337 is not a song.
        guard let audio = links.first(where: { isAudioPath($0.absoluteString) || $0.host?.hasSuffix("wavlake.com") == true })
                ?? (kind == 36787 ? links.first : nil) else { return nil }
        let title = first("title") ?? first("subject") ?? ""
        guard !title.isEmpty else { return nil }
        let isWavlake = first("client") == "wavlake" || audio.host?.hasSuffix("wavlake.com") == true
        let preview = first("access_mode") == "paywall" || audio.query?.contains("preview=true") == true
        return NostrTrack(
            eventId: eventId, kind: kind, pubkey: pubkey.lowercased(), d: d, createdAt: createdAt,
            title: title, artist: first("artist"), album: first("album"),
            audioURL: audio, fallbacks: links.filter { $0 != audio },
            artworkURL: (first("image") ?? first("cover") ?? first("thumb")).flatMap(webURL),
            duration: first("duration").flatMap(seconds),
            wavlakeID: isWavlake ? d.lowercased() : nil,
            isPreview: preview,
            pageURL: preview ? fullSongPage(first("alt")) : nil,
            trackNumber: first("track_number").flatMap(position),
            discNumber: first("disc_number").flatMap(position),
            deleted: tags.contains { $0.first == "deleted" },
            genres: tags.filter { $0.count >= 2 && $0[0] == "t" }.map { $0[1] },
            notes: content,
            zapTags: tags.filter { $0.first == "zap" })
    }

    /// Seconds from a `duration` tag: "178", "84.5", or milliseconds
    /// ("179775", seen on 31337) when the number can't be seconds of a song.
    static func seconds(_ raw: String) -> Int? {
        guard let value = Double(raw.trimmingCharacters(in: .whitespaces)), value.isFinite, value > 0 else { return nil }
        let secs = value > 36_000 ? value / 1000 : value
        return secs >= 1 ? Int(secs.rounded()) : nil
    }

    /// A track or disc number from "3" or "3/12" (gruuv), else nil.
    static func position(_ raw: String) -> Int? {
        guard let head = raw.trimmingCharacters(in: .whitespaces).split(separator: "/").first,
              let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 else { return nil }
        return n
    }

    /// The newest event for each address, minus soft-deleted ones; newest
    /// first. One author's album stays together, in disc then `track_number`
    /// order, where its newest song falls (web nostr-music.js latestSongs).
    static func latest(_ tracks: [NostrTrack]) -> [NostrTrack] {
        var byAddress: [String: NostrTrack] = [:]
        for track in tracks {
            if let have = byAddress[track.address],
               have.createdAt > track.createdAt || (have.createdAt == track.createdAt && have.eventId < track.eventId) {
                continue
            }
            byAddress[track.address] = track
        }
        let newest = byAddress.values.filter { !$0.deleted }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.eventId < $1.eventId }
        func albumKey(_ t: NostrTrack) -> String? {
            guard let album = t.album, t.trackNumber != nil else { return nil }
            return t.pubkey + "|" + album.trimmingCharacters(in: .whitespaces).lowercased()
        }
        var albums: [String: [NostrTrack]] = [:]
        for track in newest { if let key = albumKey(track) { albums[key, default: []].append(track) } }
        var out: [NostrTrack] = []
        for track in newest {
            guard let key = albumKey(track) else { out.append(track); continue }
            guard let group = albums.removeValue(forKey: key) else { continue }
            out += group.enumerated().sorted { a, b in
                let (x, y) = (a.element, b.element)
                if (x.discNumber ?? 1) != (y.discNumber ?? 1) { return (x.discNumber ?? 1) < (y.discNumber ?? 1) }
                if x.trackNumber != y.trackNumber { return (x.trackNumber ?? 0) < (y.trackNumber ?? 0) }
                return a.offset < b.offset
            }.map(\.element)
        }
        return out
    }

    /// Drops the songs Wavlake's own catalog already shows (by track id).
    static func removingWavlake(_ tracks: [NostrTrack], ids: Set<String>) -> [NostrTrack] {
        guard !ids.isEmpty else { return tracks }
        let lowered = Set(ids.map { $0.lowercased() })
        return tracks.filter { $0.wavlakeID.map { !lowered.contains($0) } ?? true }
    }

    private static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        return url
    }

    private static func isAudioPath(_ raw: String) -> Bool {
        let ext = (URL(string: raw)?.pathExtension ?? "").lowercased()
        return ["mp3", "m4a", "aac", "ogg", "oga", "opus", "flac", "wav", "mp4"].contains(ext)
    }

    private static func imetaFields(_ tag: [String]) -> [String: String] {
        var fields: [String: String] = [:]
        for part in tag.dropFirst() {
            guard let space = part.firstIndex(of: " ") else { continue }
            let key = String(part[..<space])
            if fields[key] == nil { fields[key] = String(part[part.index(after: space)...]) }
        }
        return fields
    }

    /// Wavlake's `alt` ends "Full song: https://wavlake.com/track/…".
    private static func fullSongPage(_ alt: String?) -> URL? {
        guard let alt, let range = alt.range(of: "https://") else { return nil }
        let link = alt[range.lowerBound...].split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return webURL(link)
    }
}
