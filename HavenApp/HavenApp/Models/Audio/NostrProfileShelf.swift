import Foundation

/// A profile's Albums/Playlists shelf in its Music tab (Logen 2026-12-06,
/// RESEARCH NV_PROFILE_MUSIC §4 B; Apple twin of web `profileShelf` in
/// readers/nostr-playlists.js). Each of the person's 34139s with its tracks,
/// in the list's order, taken from their own songs already loaded. Refs to
/// anyone else's songs and songs not loaded or gone are dropped; a list with
/// none left is not shown. Pure so it can be unit tested.
struct NostrProfileShelf: Equatable {
    struct Album: Identifiable, Equatable {
        let list: NostrPlaylist
        let tracks: [NostrTrack]
        /// Each track's number: its place among the 34139's track tags
        /// (1-based), so a song that isn't loaded leaves its number out
        /// rather than renumbering the rest.
        let numbers: [Int]
        /// Every track tag is their own song: an album, drawn numbered.
        /// A list with anyone else's songs is a playlist and isn't.
        let isAlbum: Bool
        var id: String { list.address }
    }

    /// "Albums" when every list holds only their own songs (Sunami posts
    /// albums as playlists), else "Playlists".
    let label: String
    let albums: [Album]

    static func build(lists: [NostrPlaylist], songs: [NostrTrack], pubkey: String) -> NostrProfileShelf {
        let owner = pubkey.lowercased()
        let have = Dictionary(songs.map { ($0.address, $0) }, uniquingKeysWith: { a, _ in a })
        func own(_ ref: String) -> Bool { ref.split(separator: ":", maxSplits: 2).dropFirst().first.map(String.init) == owner }
        let mine = NostrPlaylist.latest(lists).filter { $0.pubkey == owner }
        let albums = mine.map { list -> Album in
            let kept = list.refs.enumerated().compactMap { i, ref in own(ref) ? have[ref].map { (i + 1, $0) } : nil }
            return Album(list: list, tracks: kept.map(\.1), numbers: kept.map(\.0), isAlbum: list.refs.allSatisfy(own))
        }
        .filter { !$0.tracks.isEmpty }
        let allOwn = albums.allSatisfy(\.isAlbum)
        return NostrProfileShelf(label: allOwn ? "Albums" : "Playlists", albums: albums)
    }

    static func songCount(_ n: Int) -> String { n == 1 ? "1 song" : "\(n) songs" }
}
