import Foundation

/// The Audio sheet's Yours list (UX plan item 5): your own songs, albums
/// grouped by their `album` tag, newest first.
enum OwnAudioGrouping {
    struct Album: Identifiable, Equatable {
        let title: String
        /// In track order.
        let tracks: [NostrTrack]
        var id: String { Self.key(title) }
        var artworkURL: URL? { tracks.first { $0.artworkURL != nil }?.artworkURL }
        var artist: String? { tracks.first { $0.artist?.isEmpty == false }?.artist }
        var genre: String? { tracks.first { !$0.genres.isEmpty }?.genres.first }
        var newest: Int { tracks.map(\.createdAt).max() ?? 0 }

        static func key(_ title: String) -> String {
            title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    enum Item: Identifiable, Equatable {
        case song(NostrTrack)
        case album(Album)

        var id: String {
            switch self {
            case .song(let t): return "song:" + t.address
            case .album(let a): return "album:" + a.id
            }
        }

        var newest: Int {
            switch self {
            case .song(let t): return t.createdAt
            case .album(let a): return a.newest
            }
        }
    }

    /// Only `owner`'s own songs (newest event per address), minus the ones
    /// removed here. Two or more songs with the same album tag are an album;
    /// one alone is still an album when it carries a track number.
    static func items(_ tracks: [NostrTrack], owner: String, removed: Set<String> = []) -> [Item] {
        let mine = NostrTrack.latest(tracks.filter { $0.pubkey == owner.lowercased() && !removed.contains($0.address) })
        var byAlbum: [String: [NostrTrack]] = [:]
        var singles: [NostrTrack] = []
        for t in mine {
            if let album = t.album, !Album.key(album).isEmpty {
                byAlbum[Album.key(album), default: []].append(t)
            } else {
                singles.append(t)
            }
        }
        var out = singles.map(Item.song)
        for (_, group) in byAlbum {
            if group.count == 1, group[0].trackNumber == nil {
                out.append(.song(group[0]))
            } else {
                let title = group.max { $0.createdAt < $1.createdAt }?.album ?? ""
                out.append(.album(Album(title: title, tracks: ordered(group))))
            }
        }
        return out.sorted { $0.newest != $1.newest ? $0.newest > $1.newest : $0.id < $1.id }
    }

    /// Track number first (songs without one last), then oldest first.
    static func ordered(_ tracks: [NostrTrack]) -> [NostrTrack] {
        tracks.sorted { a, b in
            switch (a.trackNumber, b.trackNumber) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.createdAt != b.createdAt ? a.createdAt < b.createdAt : a.d < b.d
            }
        }
    }

    /// NIP-09 deletion request tags for one of your songs: the event and
    /// its address, so a relay drops the replaceable too.
    static func deletionTags(_ track: NostrTrack) -> [[String]] {
        [["e", track.eventId], ["a", track.address], ["k", String(track.kind)]]
    }
}
