import SwiftUI

/// A Nostr song (36787 / 31337) quoted in a note, e.g. from "Post about
/// this": its art, title and artist with a play button, instead of the
/// lyrics text the plain quote card would print. Tap plays it (or pauses it
/// when it is the one playing); long-press shares it.
struct NostrSongQuoteCard: View {
    let track: NostrTrack
    @ObservedObject private var player = MusicPlayerService.shared
    @ObservedObject private var nostr = NostrService.shared
    @State private var sheet: MusicSheet?

    /// A quoted note's kind and tags as a playable song, else nil.
    static func track(of note: FeedNote) -> NostrTrack? {
        guard NostrTrack.kinds.contains(note.kind) else { return nil }
        let song = NostrTrack.parse(kind: note.kind, eventId: note.id, pubkey: note.pubkey,
                                    createdAt: Int(FeedEventTime.seconds(note.createdAt)), tags: note.tags,
                                    content: note.content)
        return song?.deleted == false ? song : nil
    }

    private var artist: String { track.artist ?? nostr.profiles[track.pubkey]?.bestName ?? "Nostr" }
    private var isCurrent: Bool { player.current?.id == PlayerTrack.nostrID(track) }
    private var isPlaying: Bool { isCurrent && player.isPlaying }

    var body: some View {
        cardFace
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.platformTertiaryGroupedBackground))
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .onTapGesture(perform: playOrPause)
            .contextMenu { shareItems }
            .modifier(SongCardAccessibility(title: track.title, artist: artist, isPlaying: isPlaying, action: playOrPause))
            .onAppear {
                if nostr.profiles[track.pubkey] == nil { nostr.fetchMissingProfiles(for: [track.pubkey]) }
            }
            .modifier(MusicSheetHost(sheet: $sheet))
            .environmentObject(NostrService.shared)
            .environmentObject(ConfigService.shared)
            .environmentObject(RelayProcessManager.shared)
    }

    private var shareItems: some View {
        NostrSongShareItems(address: track.address, title: track.title, artist: artist) { sheet = .share($0) }
    }

    private var cardFace: some View {
        HStack(spacing: 12) {
            MusicArtwork(url: track.artworkURL, size: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(isCurrent ? .accentText : .primary)
                    .lineLimit(2)
                HStack(spacing: 5) {
                    if track.isPreview {
                        Text("Preview")
                            .font(.appSystem(size: 10, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.2)))
                    }
                    Text(artist).lineLimit(1)
                    if let duration = track.duration {
                        Text("· " + MusicTime.format(Double(duration))).monospacedDigit()
                    }
                }
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                Label("Song", systemImage: "music.note")
                    .font(.appSystem(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                .font(.appSystem(size: 36))
                .foregroundColor(.accentText)
        }
    }

    private func playOrPause() {
        if isCurrent {
            player.togglePlayPause()
        } else {
            NostrSongZapTags.remember([track])
            player.play(tracks: [PlayerTrack(track, artistName: artist)], startAt: 0)
        }
    }
}

/// One button for VoiceOver: what the song is and what a tap does.
private struct SongCardAccessibility: ViewModifier {
    let title: String
    let artist: String
    let isPlaying: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Song: \(title) by \(artist)")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(isPlaying ? "Pauses the song" : "Plays the song")
            .accessibilityAction(.default, action)
    }
}
