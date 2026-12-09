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
        let albums = mine.map { list in Album(list: list, tracks: list.refs.filter(own).compactMap { have[$0] }) }
            .filter { !$0.tracks.isEmpty }
        let allOwn = albums.allSatisfy { $0.list.refs.allSatisfy(own) }
        return NostrProfileShelf(label: allOwn ? "Albums" : "Playlists", albums: albums)
    }

    static func songCount(_ n: Int) -> String { n == 1 ? "1 song" : "\(n) songs" }
}
