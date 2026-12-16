import SwiftUI

/// "Play music" in the voice room: your own songs (OwnAudioLibrary, the
/// Audio sheet's Yours list); a tap plays one into the room (RoomMusic) and
/// closes this. Android twin: ui/screens/groups/RoomMusicPickerSheet.kt.
struct RoomMusicPickerSheet: View {
    @ObservedObject private var library = OwnAudioLibrary.shared
    @Environment(\.dismiss) private var dismiss

    private var songs: [NostrTrack] {
        let owner = library.owner
        return NostrTrack.latest(library.tracks.filter { $0.pubkey == owner && !library.removed.contains($0.address) })
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        NavigationStack {
            Group {
                if songs.isEmpty {
                    if library.isLoading {
                        ProgressView("Loading your music…")
                    } else {
                        ContentUnavailableView("No music of yours yet",
                                               systemImage: "music.note",
                                               description: Text("Songs you add under Audio › Yours show here."))
                    }
                } else {
                    List(songs, id: \.address) { song in
                        Button { pick(song) } label: { row(song) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("roomMusicSong")
                    }
                }
            }
            .navigationTitle("Play music")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .safeAreaInset(edge: .bottom) {
                Text("Everyone in the room hears it through your microphone. Headphones sound best.")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(12)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .task { if library.tracks.isEmpty { await library.load() } }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 440)
        #endif
    }

    private func row(_ song: NostrTrack) -> some View {
        HStack(spacing: 12) {
            MusicArtwork(url: song.artworkURL, size: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.appSystem(size: 15, weight: .semibold)).lineLimit(1)
                if let artist = song.artist, !artist.isEmpty {
                    Text(artist).font(.appSystem(size: 13)).foregroundColor(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "play.circle").font(.appSystem(size: 22)).foregroundColor(.accentText)
        }
        .contentShape(Rectangle())
    }

    private func pick(_ song: NostrTrack) {
        dismiss()
        let me = ConfigService.shared.activeAccountHexPubkey
        Task { await GroupVoiceService.shared.music.play(song, me: me) }
    }
}
