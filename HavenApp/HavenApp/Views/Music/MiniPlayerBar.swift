import AVKit
import Combine
import SwiftUI

// MARK: - Mini player

/// Sits above the tab bar whenever a track is loaded, on every tab: artwork,
/// title, play/pause and next, with a thin progress line. Tap it for the
/// full controls; the ✕ stops the music and hides it.
struct MiniPlayerBar: View {
    @ObservedObject private var player = MusicPlayerService.shared
    @ObservedObject private var row = FloatingButtonRow.shared
    #if os(macOS)
    /// The Mac has no app-wide host: each window's bar opens its own.
    @State private var showingFull = false
    #endif

    /// Same height as the floating Post / Blossom / Relay capsule, so the
    /// two read as one row.
    static let height: CGFloat = FloatingButtonRow.buttonHeight

    var body: some View {
        if let track = player.current {
            // Sharing the row with a floating button leaves no room for skip;
            // play and ✕ stay, and skip lives in the full player.
            let compact = row.reservedWidth > 0
            HStack(spacing: 8) {
                // Round, so it sits inside the capsule's end instead of
                // poking its corners out of the curve.
                MusicArtwork(url: track.artworkURL, size: 40)
                    // A live stream or a minimized clip shows its own picture,
                    // moving, over its image (the fallback while it loads).
                    .overlay {
                        if let visible = player.visiblePlayer {
                            MiniPlayerVideo(player: visible)
                                .id(ObjectIdentifier(visible))
                        }
                    }
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.appSystem(size: 14, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        if track.isLive { LiveBadge() }
                        Text(track.artist).font(.appSystem(size: 12)).foregroundColor(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(track.source == .web ? "Opens the page" : "Opens the player")
                .accessibilityAction { openPlayer() }
                if player.isBuffering && player.isPlaying {
                    ProgressView().controlSize(.small).frame(width: 44, height: 44)
                } else {
                    Button(action: player.togglePlayPause) {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.appSystem(size: 18, weight: .bold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                }
                if track.skipsBySeconds && !track.isLive && !compact {
                    // Episodes and web pages: back 15 s and forward 30 s
                    // in place of next (Audio plan B2).
                    AudioSkipButton(forward: false)
                    AudioSkipButton(forward: true)
                } else if !track.playsOnce && !compact {
                    Button(action: player.next) {
                        Image(systemName: "forward.fill")
                            .font(.appSystem(size: 15, weight: .bold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.hasNext)
                    .opacity(player.hasNext ? 1 : 0.35)
                    .accessibilityLabel("Next song")
                }
                Button(action: player.stop) {
                    Image(systemName: "xmark")
                        .font(.appSystem(size: 13, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(track.isVideo ? "Stop video" : track.source == .web ? "Close page" : "Stop music")
            }
            .padding(.leading, 4)
            .frame(height: Self.height)
            .overlay(alignment: .bottom) {
                // Progress along the bottom edge, inside the bar.
                GeometryReader { geo in
                    Capsule()
                        .fill(Color.havenPurple)
                        .frame(width: !track.isLive && player.duration > 0 ? geo.size.width * min(1, player.elapsed / player.duration) : 0)
                }
                .frame(height: 2)
                .padding(.horizontal, 14)
                .padding(.bottom, 2)
            }
            .foregroundColor(.primary)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.ink.opacity(0.12), lineWidth: 1))
            .shadow(color: Color.shade.opacity(0.25), radius: 8, y: 2)
            .contentShape(Capsule())
            .onTapGesture { openPlayer() }
            .contextMenu {
                Button { openPlayer() } label: { Label("Open player", systemImage: "music.note") }
                MusicNowPlayingPageActions(track: track)
            }
            #if os(macOS)
            .sheet(isPresented: $showingFull) { PlayerSheet() }
            #endif
        }
    }
}

extension MiniPlayerBar {
    /// iPhone and iPad: the app shell presents it (`PlayerSheetHost`), so
    /// it stays up when typing hides the dock this bar rides in.
    private func openPlayer() {
        #if os(macOS)
        showingFull = true
        #else
        // A minimized web page opens again as the page, not as the player.
        if player.current?.source == .web {
            InAppBrowser.reopenMinimized()
        } else {
            player.showsPlayer = true
        }
        #endif
    }
}

struct LiveBadge: View {
    var body: some View {
        Text("LIVE")
            .font(.appSystem(size: 10, weight: .heavy))
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.red))
    }
}

/// The bar's moving picture: hidden over the artwork until a frame is on
/// it, then faded in, so the circle never flashes black (media engine E2).
private struct MiniPlayerVideo: View {
    let player: AVPlayer
    @State private var frameReady = false

    var body: some View {
        InlinePlayerLayer(player: player, videoGravity: .resizeAspectFill, keepsPlayingInBackground: true,
                          onReadyForDisplay: { ready in
                              withAnimation(.easeOut(duration: 0.15)) { frameReady = ready }
                          })
            .opacity(frameReady ? 1 : 0)
            .allowsHitTesting(false)
    }
}
