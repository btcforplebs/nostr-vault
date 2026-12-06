import Combine
import SwiftUI

/// "Playlists from your follows" in the Music tab (gruuv fit item 4): kind
/// 34139 playlists, a tap opens its songs in order. Hidden while there are none.
struct NostrPlaylistShelf: View {
    @ObservedObject private var source = NostrPlaylistSource.shared
    @ObservedObject private var nostr = NostrService.shared
    @State private var followCount = FeedService.shared.followedPubkeys.count
    @State private var open: NostrPlaylist?

    var body: some View {
        Group {
            if !source.playlists.isEmpty {
                MusicSectionHeader(title: "Playlists from your follows") { EmptyView() }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(source.playlists) { list in
                            MusicCollectionTile(title: list.title, subtitle: nostr.profiles[list.pubkey]?.bestName ?? "Playlist",
                                                art: list.imageURL, round: false, size: 130) { open = list }
                        }
                    }
                }
                .onAppear {
                    let missing = Set(source.playlists.map(\.pubkey)).filter { nostr.profiles[$0] == nil }
                    if !missing.isEmpty { nostr.fetchMissingProfiles(for: Array(missing)) }
                }
            }
        }
        .task(id: followCount) { await source.load() }
        .onReceive(FeedService.shared.$followedPubkeys.map(\.count).removeDuplicates()) { followCount = $0 }
        .onReceive(ConfigService.shared.$config.map(\.blockedNpubsPerAccount).removeDuplicates()) { _ in source.refresh() }
        .sheet(item: $open) { NostrPlaylistPage(playlist: $0) }
    }
}

/// One playlist's songs, in its order.
struct NostrPlaylistPage: View {
    let playlist: NostrPlaylist
    @Environment(\.dismiss) private var dismiss
    @State private var songs: [NostrTrack]?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        MusicArtwork(url: playlist.imageURL, size: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(playlist.title).font(.appSystem(size: 20, weight: .bold))
                            Text("\(playlist.refs.count) songs").font(.appSystem(size: 13)).foregroundColor(.secondary)
                        }
                    }
                    if let summary = playlist.summary {
                        Text(summary).font(.appSystem(size: 14)).foregroundColor(.secondary)
                    }
                    if let songs {
                        if songs.isEmpty {
                            Text("None of its songs could be found.").font(.appSystem(size: 14)).foregroundColor(.secondary)
                        } else {
                            NostrTrackList(tracks: songs)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .padding()
            }
            .navigationTitle(playlist.title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .task { songs = await NostrPlaylistSource.songs(of: playlist) }
    }
}
