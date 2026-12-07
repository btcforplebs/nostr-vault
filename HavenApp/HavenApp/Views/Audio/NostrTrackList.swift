import SwiftUI

/// Songs posted on Nostr (Audio plan B3), in the Music tab and on a profile.
/// Tap plays from that song on (or pauses the one playing). A paywalled
/// Wavlake song plays its preview and says so.
struct NostrTrackList: View {
    let tracks: [NostrTrack]
    @ObservedObject private var player = MusicPlayerService.shared
    @ObservedObject private var nostr = NostrService.shared
    /// "Post about this" opens compose here.
    @State private var sheet: MusicSheet?

    var body: some View {
        LazyVStack(spacing: 4) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, track in
                let playerID = PlayerTrack.nostrID(track)
                NostrTrackRow(track: track, artist: artistName(track),
                              isCurrent: player.current?.id == playerID, isPlaying: player.isPlaying)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(player.current?.id == playerID && player.isPlaying ? "Pauses the song" : "Plays the song")
                    .onTapGesture {
                        if player.current?.id == playerID {
                            player.togglePlayPause()
                        } else {
                            player.play(tracks: tracks.map { PlayerTrack($0, artistName: artistName($0)) },
                                        startAt: offset)
                        }
                    }
                    // Long-press (right-click on the Mac): share the song.
                    .contextMenu {
                        NostrSongShareItems(address: track.address, title: track.title, artist: artistName(track)) {
                            sheet = .share($0)
                        }
                    }
            }
        }
        .modifier(MusicSheetHost(sheet: $sheet))
        .environmentObject(NostrService.shared)
        .environmentObject(ConfigService.shared)
        .environmentObject(RelayProcessManager.shared)
        .onAppear {
            let missing = Set(tracks.map(\.pubkey)).filter { nostr.profiles[$0] == nil }
            if !missing.isEmpty { nostr.fetchMissingProfiles(for: Array(missing)) }
        }
    }

    /// The song's own artist tag, else the poster's name.
    private func artistName(_ track: NostrTrack) -> String {
        track.artist ?? nostr.profiles[track.pubkey]?.bestName ?? "Nostr"
    }
}

private struct NostrTrackRow: View {
    let track: NostrTrack
    let artist: String
    let isCurrent: Bool
    let isPlaying: Bool

    var body: some View {
        HStack(spacing: 12) {
            MusicArtwork(url: track.artworkURL, size: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if isCurrent {
                        Image(systemName: isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                            .font(.appSystem(size: 16, weight: .bold))
                            .foregroundColor(.white)
                            .shadow(radius: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(isCurrent ? .accentText : .primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if track.isPreview {
                        Text("Preview")
                            .font(.appSystem(size: 10, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.2)))
                    }
                    Text(artist).lineLimit(1)
                }
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            if let duration = track.duration {
                Text(MusicTime.format(Double(duration)))
                    .font(.appSystem(size: 12).monospacedDigit())
                    .foregroundColor(.secondary)
            }
            // Zap the artist (the song's signer) right from the list; the zap names the song (`a`).
            AudioZapPill(pubkey: track.pubkey, artist: artist, inset: 8,
                         item: AudioZapItem(target: .track(address: track.address)),
                         compact: true, saysWhenNoAddress: true)
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
        .padding(.vertical, 4)
    }
}
