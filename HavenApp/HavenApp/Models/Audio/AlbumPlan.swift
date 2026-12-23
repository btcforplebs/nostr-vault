import Foundation

/// One track on the album form: a new file (uploading or uploaded) or a song
/// already out (its tags, for an edit with the same `d`).
struct AlbumTrackDraft: Identifiable, Equatable, Sendable {
    enum Upload: Equatable, Sendable {
        case uploading
        case failed(String)
        case done(PublishedAudio)
    }

    /// The song's `d`; kept across edits.
    let id: String
    var title: String
    /// A new file's upload. nil for a song already out.
    var upload: Upload?
    /// A song already out: its tags as published.
    var original: [[String]]?
    /// A song already out: its event's text (lyrics or notes), kept on save.
    var content = ""

    static func new(d: String = MusicTrackBuilder.newD(), title: String) -> AlbumTrackDraft {
        AlbumTrackDraft(id: d, title: title, upload: .uploading, original: nil)
    }

    static func existing(d: String, title: String, tags: [[String]], content: String) -> AlbumTrackDraft {
        AlbumTrackDraft(id: d, title: title, upload: nil, original: tags, content: content)
    }
}

/// A song's event as published: its tags and its text.
struct AlbumSong: Equatable, Sendable {
    var tags: [[String]]
    var content: String
}

/// The album form's rules (UX plan item 4). There is no album event (Logen,
/// 2026-12-06): an album is the songs that share its `album` tag, each with
/// its `track_number`. Nothing goes out until every track is ready, so a
/// half album is never published.
enum AlbumPlan {
    struct Details: Equatable, Sendable {
        var title = ""
        var artist = ""
        var image = ""
        var genre = ""
    }

    /// The album as the form opened it, so a save can tell what was edited.
    struct Opened: Equatable, Sendable {
        var details = Details()
        var tracks: [AlbumTrackDraft] = []
    }

    /// Why Publish is greyed out, or nil when it can go.
    static func problem(_ details: Details, tracks: [AlbumTrackDraft]) -> String? {
        if details.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Name the album." }
        if tracks.isEmpty { return "Add at least one track." }
        for (i, t) in tracks.enumerated() {
            let n = i + 1
            if t.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Track \(n) needs a title." }
            switch t.upload {
            case .uploading?: return "Track \(n) is still uploading."
            case .failed?: return "Track \(n) didn't reach a server. Remove it or try again."
            case .done?, nil: continue
            }
        }
        return nil
    }

    /// One 36787 per new track, numbered in the order shown, and one per song
    /// already out that the edit changes (`AlbumSongEdit`); an untouched song
    /// isn't sent again. nil while `problem` has a reason.
    static func templates(_ details: Details, tracks: [AlbumTrackDraft], opened: Opened = Opened()) -> [AudioEventTemplate]? {
        guard problem(details, tracks: tracks) == nil else { return nil }
        func clean(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let reordered = tracks.map(\.id) != opened.tracks.map(\.id)
        return tracks.enumerated().compactMap { i, t in
            if let original = t.original {
                let edit = AlbumSongEdit.template(t, tags: original, details: details, opened: opened,
                                                  number: reordered ? i + 1 : nil)
                return edit.tags == original ? nil : edit
            }
            let fields = MusicTrackBuilder.Fields(
                title: t.title.trimmingCharacters(in: .whitespacesAndNewlines), artist: clean(details.artist),
                album: clean(details.title), image: clean(details.image),
                genres: clean(details.genre).map { [$0] } ?? [], trackNumber: i + 1)
            guard case .done(let audio)? = t.upload else { return nil }
            var song = MusicTrackBuilder.Song(d: t.id, title: fields.title, artist: fields.artist, album: fields.album,
                                              image: fields.image, audio: audio, genres: fields.genres)
            song.trackNumber = i + 1
            return MusicTrackBuilder.song(song)
        }
    }

    /// The tracks with each song's newest event (`latest`, by `d`) under the
    /// person's edits. A song that wasn't read keeps the copy it has.
    static func rereading(_ tracks: [AlbumTrackDraft], latest: [String: AlbumSong]) -> [AlbumTrackDraft] {
        tracks.map { t in
            guard t.original != nil, let song = latest[t.id] else { return t }
            var out = t
            out.original = song.tags
            out.content = song.content
            return out
        }
    }

    /// Moves one track up (-1) or down (+1); out of range does nothing.
    static func move(_ tracks: [AlbumTrackDraft], index: Int, by step: Int) -> [AlbumTrackDraft] {
        let target = index + step
        guard tracks.indices.contains(index), tracks.indices.contains(target) else { return tracks }
        var out = tracks
        out.swapAt(index, target)
        return out
    }

    /// Songs that were on the album when the form opened and aren't now:
    /// each gets a deletion request when the edit goes out.
    static func removed(before: [AlbumTrackDraft], after: [AlbumTrackDraft]) -> [String] {
        let kept = Set(after.map(\.id))
        return before.filter { $0.original != nil && !kept.contains($0.id) }.map(\.id)
    }
}
