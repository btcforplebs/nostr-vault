import SwiftUI
import AVKit
import AVFoundation

// MARK: - VideoControlBar

/// Bottom control rail for the full-screen player: a row of extras (skip,
/// speed, captions, AirPlay, PiP; VideoExtraControls) over
/// play/pause · elapsed · scrubber · duration · mute.
struct VideoControlBar: View {
    let player: AVPlayer
    /// Non-nil shows the PiP button (iOS devices where PiP is currently possible).
    var onPiP: (() -> Void)? = nil
    /// Called on any control interaction so the container can restart its auto-hide timer.
    var onInteract: (() -> Void)? = nil
    /// Play for a live stream: rejoins the broadcast instead of `play()`,
    /// which does nothing on an item left behind the live window.
    var onResumeLive: (() -> Void)? = nil
    /// Live, or someone else's player: no skip or speed.
    var isLive: Bool = false
    /// Non-nil shows Minimize: the clip carries on in the mini player.
    var onMinimize: (() -> Void)? = nil

    @State private var isPlaying: Bool = true
    @State private var isMuted: Bool = false
    @State private var elapsed: Double = 0
    @State private var duration: Double = 0
    /// The token plus the player that issued it (see VideoScrubber).
    @State private var timeObserver: (player: AVPlayer, token: Any)?

    var body: some View {
        VStack(spacing: 2) {
            VideoExtraControls(player: player, isLive: isLive, onPiP: onPiP, onInteract: onInteract,
                               onMinimize: onMinimize)
            mainRow
        }
        .onReceive(player.publisher(for: \.timeControlStatus)) { status in
            isPlaying = (status != .paused)
        }
        .onAppear {
            isMuted = player.isMuted
            startObserving()
        }
        .onDisappear { stopObserving() }
        .onChange(of: ObjectIdentifier(player)) { _, _ in
            stopObserving()
            startObserving()
        }
    }

    private var mainRow: some View {
        HStack(spacing: 12) {
            Button {
                onInteract?()
                if isPlaying {
                    player.pause()
                } else if let onResumeLive {
                    onResumeLive()
                } else {
                    player.play()
                }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.appSystem(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if VideoPlayerControls.showsTimeline(isLive: isLive) {
                Text(Self.timeString(elapsed))
                    .font(.appSystem(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(.white.opacity(0.85))

                VideoScrubber(player: player, onScrub: { onInteract?() })

                Text(Self.timeString(duration))
                    .font(.appSystem(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(.white.opacity(0.85))
            } else {
                // A stream has no length to scrub: the dead bar read 0:00.
                LiveBadge()
                Spacer(minLength: 0)
            }

            Button {
                onInteract?()
                isMuted.toggle()
                player.isMuted = isMuted
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.appSystem(size: 15, weight: .medium))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func startObserving() {
        guard timeObserver == nil else { return }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        let player = player
        let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            elapsed = CMTimeGetSeconds(time)
            if let itemDuration = player.currentItem?.duration,
               itemDuration.isValid, !itemDuration.isIndefinite {
                duration = CMTimeGetSeconds(itemDuration)
            }
        }
        timeObserver = (player, token)
    }

    private func stopObserving() {
        if let observer = timeObserver {
            observer.player.removeTimeObserver(observer.token)
            timeObserver = nil
        }
    }

    static func timeString(_ seconds: Double) -> String { VideoPlayerControls.clock(seconds) }
}
