import SwiftUI

/// The Audio sheet's Yours list (UX plan item 5): your songs and albums
/// (edit, remove) and the shows you publish (new episode, manage).
struct AudioYoursSection: View {
    let onEditSong: (NostrTrack) -> Void
    let onEditAlbum: (OwnAudioGrouping.Album) -> Void
    let onNewEpisode: (String) -> Void

    @ObservedObject private var library = OwnAudioLibrary.shared
    @ObservedObject private var shows = OwnPodcastShows.shared
    @ObservedObject private var loader = PodcastNostrShowLoader.shared
    @ObservedObject private var config = ConfigService.shared
    @State private var confirm: Removal?
    @State private var error: String?

    private struct Removal: Identifiable {
        let title: String
        let tracks: [NostrTrack]
        var id: String { tracks.map(\.address).joined() }
    }

    var body: some View {
        let items = library.items
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Yours")
                    .font(.appSystem(size: 18, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if library.isLoading { ProgressView().controlSize(.small) }
            }
            Text("Songs, albums and shows you've put out. Edits replace what's there.")
                .font(.appSystem(size: 12)).foregroundColor(.secondary)
            if items.isEmpty && shows.keys.isEmpty && !library.isLoading {
                Text("Nothing yet.").font(.appSystem(size: 13)).foregroundColor(.secondary)
            }
            ForEach(items) { item in
                switch item {
                case .song(let track):
                    row(art: track.artworkURL, title: track.title, subtitle: track.artist ?? "Song",
                        primary: ("Edit", "pencil", { onEditSong(track) }),
                        remove: Removal(title: track.title, tracks: [track]))
                case .album(let album):
                    row(art: album.artworkURL, title: album.title,
                        subtitle: "Album · \(album.tracks.count) \(album.tracks.count == 1 ? "track" : "tracks")",
                        primary: ("Edit", "pencil", { onEditAlbum(album) }),
                        remove: Removal(title: album.title, tracks: album.tracks))
                }
            }
            ForEach(shows.keys, id: \.self) { key in
                let show = loader.show(key)
                row(art: show?.imageURL.flatMap(PodcastEpisodeRef.httpURL), title: show?.title ?? "Your show",
                    subtitle: show.map { "Show · " + PodcastCountText.episodes($0.episodes.count) } ?? "Show · not out yet",
                    primary: ("New episode", "plus", { onNewEpisode(key) }),
                    secondary: ("Manage", "slider.horizontal.3", { manage(key) }))
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.appSystem(size: 13)).foregroundColor(.secondary)
            }
        }
        .task(id: config.activeAccountHexPubkey) {
            await library.load()
            await shows.refresh()
        }
        .confirmationDialog(confirm.map { "Remove \($0.title)?" } ?? "", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let confirm { remove(confirm) } }
        } message: {
            Text("Asks relays to delete it. Some relays and apps may keep a copy.")
        }
    }

    private typealias Action = (title: String, symbol: String, run: () -> Void)

    private func row(art: URL?, title: String, subtitle: String, primary: Action,
                     secondary: Action? = nil, remove: Removal? = nil) -> some View {
        HStack(spacing: 10) {
            MusicArtwork(url: art, size: 44).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.appSystem(size: 14, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.appSystem(size: 12)).foregroundColor(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button(action: primary.run) {
                Label(primary.title, systemImage: primary.symbol).lineLimit(1).fixedSize()
            }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("\(primary.title) \(title)")
            if let secondary {
                Button(action: secondary.run) { Image(systemName: secondary.symbol) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("\(secondary.title) \(title)")
            }
            if let remove {
                Button(role: .destructive) { confirm = remove } label: { Image(systemName: "trash") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Remove \(title)")
            }
        }
    }

    private func remove(_ r: Removal) {
        error = nil
        Task {
            do { try await library.remove(r.tracks) } catch { self.error = "Couldn't remove \(r.title). Try again." }
        }
    }

    /// A show is managed on its own page in the Podcasts tab.
    private func manage(_ key: String) {
        AudioTabState.shared.tab = .podcasts
        PodcastsTabState.shared.path = [.manageShow(key)]
        AudioPublishSheetState.shared.close()
    }
}
