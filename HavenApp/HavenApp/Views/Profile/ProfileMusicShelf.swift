import SwiftUI

/// The top of a profile's Music tab (Logen 2026-12-06, RESEARCH
/// NV_PROFILE_MUSIC §4 B; Apple twin of web ProfileMusic.jsx): their albums or
/// playlists (kind 34139, `NostrProfileShelf`) as a row of covers. Pressing a
/// cover opens its songs in the album's own order under the row; pressing a
/// song plays the album from there. Hidden while they have none.
struct ProfileMusicShelf: View {
    let pubkey: String
    /// The relays the profile reads their songs from (`extrasRelays`).
    let relays: [URL]
    /// Their songs on Nostr, already loaded and filtered.
    let songs: [NostrTrack]
    @State private var lists: [NostrPlaylist] = []
    @State private var open: String?
    @State private var loadedFor = ""

    private var shelf: NostrProfileShelf { .build(lists: lists, songs: songs, pubkey: pubkey) }

    var body: some View {
        let shelf = shelf
        VStack(alignment: .leading, spacing: 12) {
            if !shelf.albums.isEmpty {
                MusicSectionHeader(title: shelf.label) { EmptyView() }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(shelf.albums) { album in
                            MusicCollectionTile(title: album.list.title,
                                                subtitle: NostrProfileShelf.songCount(album.tracks.count),
                                                art: album.list.imageURL, round: false, size: 130) {
                                open = open == album.id ? nil : album.id
                            }
                        }
                    }
                }
                if let album = shelf.albums.first(where: { $0.id == open }) {
                    HStack {
                        Text(album.list.title).font(.appSystem(size: 17, weight: .bold)).lineLimit(1)
                        Spacer()
                        Button("Close") { open = nil }.font(.appSystem(size: 13))
                    }
                    // An album reads as one: numbered rows, no repeated cover.
                    NostrTrackList(tracks: album.tracks, numbers: album.isAlbum ? album.numbers : nil)
                }
            }
        }
        .task(id: pubkey + ":" + String(relays.count)) { await load() }
    }

    private func load() async {
        guard !relays.isEmpty else { return }
        let who = pubkey.lowercased()
        if loadedFor != who { lists = []; open = nil; loadedFor = who }
        let events = await ZapHistoryService.query(
            filters: [["kinds": [NostrPlaylist.kind], "authors": [pubkey], "limit": 50]], relays: relays, timeout: 8)
        let parsed = events.compactMap { event -> NostrPlaylist? in
            guard let id = event["id"] as? String, (event["pubkey"] as? String)?.lowercased() == who,
                  let kind = event["kind"] as? Int, let tags = event["tags"] as? [[String]],
                  let created = (event["created_at"] as? NSNumber)?.intValue else { return nil }
            return NostrPlaylist.parse(kind: kind, eventId: id, pubkey: who, createdAt: created,
                                       tags: tags, content: event["content"] as? String ?? "")
        }
        // A failed fetch keeps what is shown.
        guard loadedFor == who, !parsed.isEmpty else { return }
        lists = NostrPlaylist.latest(lists + parsed)
    }
}
