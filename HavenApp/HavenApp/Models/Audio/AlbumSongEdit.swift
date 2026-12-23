import Foundation

/// An album save's edit of one song already out. It starts from the song's
/// own event and changes only what was edited on the album form: the lyrics,
/// its own artist, cover and genres, and tags we don't know all stay
/// (NV_HIDDEN_BUG_HUNT_APPLE_PAGES 1).
enum AlbumSongEdit {
    private static let titleTags: Set<String> = ["title", "subject"]
    private static let coverTags: Set<String> = ["image", "cover", "thumb"]

    /// `original`: the song's newest event, which may be newer than the one
    /// the form opened with. `opened`: the form as it opened, so a change made
    /// elsewhere since then isn't undone. `number`: the song's new place, or
    /// nil when the track order wasn't touched.
    static func template(_ track: AlbumTrackDraft, tags original: [[String]], details: AlbumPlan.Details,
                         opened: AlbumPlan.Opened, number: Int?) -> AudioEventTemplate {
        var tags = original
        let oldTitle = value(tags, ["title"]) ?? value(tags, ["subject"]) ?? ""
        let oldArtist = value(tags, ["artist"])

        let shownTitle = opened.tracks.first { $0.id == track.id }.map { trim($0.title) } ?? oldTitle
        let title = trim(track.title) == shownTitle ? oldTitle : trim(track.title)
        if title != oldTitle {
            let name = value(tags, ["title"]) == nil && !oldTitle.isEmpty ? "subject" : "title"
            set(&tags, names: titleTags, old: oldTitle, new: title, adding: name)
        }
        // A song moved to another album meanwhile stays there.
        let album = value(tags, ["album"]) ?? "", was = opened.details
        if trim(details.title) != trim(was.title),
           was.title.isEmpty || OwnAudioGrouping.Album.key(album) == OwnAudioGrouping.Album.key(was.title) {
            set(&tags, names: ["album"], old: album, new: trim(details.title), adding: "album")
        }
        shared(&tags, names: ["artist"], old: was.artist, new: details.artist, adding: "artist")
        shared(&tags, names: coverTags, old: was.image, new: details.image, adding: "image")
        shared(&tags, names: ["t"], old: was.genre, new: details.genre.lowercased(), adding: "t", ignoringCase: true)
        if let number, value(tags, ["track_number"]).flatMap(NostrTrack.position) != number {
            tags.removeAll { $0.first == "track_number" }
            tags.append(["track_number", String(number)])
        }
        // `alt` follows the title and artist only when it is the line we write.
        let artist = value(tags, ["artist"])
        if let i = tags.firstIndex(where: { $0 == ["alt", MusicTrackBuilder.alt(title: oldTitle, artist: oldArtist)] }) {
            tags[i][1] = MusicTrackBuilder.alt(title: title, artist: artist)
        }
        return AudioEventTemplate(kind: MusicTrackBuilder.kind, content: track.content, tags: tags)
    }

    /// A field the album form shows once for all its songs. Edited, it goes
    /// to the songs that had the shown value or none; a song with its own
    /// different value keeps it.
    private static func shared(_ tags: inout [[String]], names: Set<String>, old: String, new: String, adding name: String,
                               ignoringCase: Bool = false) {
        let old = trim(old), new = trim(new)
        let same = ignoringCase ? old.lowercased() == new.lowercased() : old == new
        guard !same else { return }
        let has = tags.contains { names.contains($0.first ?? "") && $0.count >= 2 && !trim($0[1]).isEmpty }
        let hadShown = !old.isEmpty && tags.contains { matches($0, names: names, old, ignoringCase) }
        guard !has || hadShown else { return }
        set(&tags, names: names, old: old, new: new, adding: name, ignoringCase: ignoringCase)
    }

    /// Replaces `old` with `new` where it stands, keeping anything after the
    /// value; removes it when `new` is empty; adds it when there was none.
    private static func set(_ tags: inout [[String]], names: Set<String>, old: String, new: String, adding name: String,
                            ignoringCase: Bool = false) {
        var placed = false
        tags = tags.compactMap { tag in
            guard matches(tag, names: names, old, ignoringCase) else { return tag }
            guard !new.isEmpty else { return nil }
            placed = true
            var t = tag
            t[1] = new
            return t
        }
        if !placed, !new.isEmpty { tags.append([name, new]) }
    }

    private static func matches(_ tag: [String], names: Set<String>, _ old: String, _ ignoringCase: Bool) -> Bool {
        guard tag.count >= 2, names.contains(tag[0]) else { return false }
        let v = trim(tag[1])
        return ignoringCase ? v.lowercased() == old.lowercased() : v == old
    }

    private static func value(_ tags: [[String]], _ names: Set<String>) -> String? {
        tags.first { $0.count >= 2 && names.contains($0[0]) && !trim($0[1]).isEmpty }.map { trim($0[1]) }
    }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
