import SwiftUI

/// The full player's controls for an episode or a web page (Audio plan B2):
/// speed, back 15 s, play / pause, forward 30 s, and next when the queue
/// has one. Songs keep shuffle / previous / next / repeat.
struct AudioSkipTransport: View {
    @ObservedObject private var player = MusicPlayerService.shared

    var body: some View {
        HStack(spacing: 0) {
            Button(action: player.cycleSpeed) {
                Text(VideoPlayerControls.speedLabel(player.rate))
                    .font(.appSystem(size: 15, weight: .bold).monospacedDigit())
                    .foregroundColor(player.rate == 1 ? .secondary : .accentText)
                    .frame(width: 48, height: 40)
                    .background(Capsule().fill(Color.havenPurple.opacity(player.rate == 1 ? 0 : 0.18)))
                    .contentShape(Capsule())
            }
            .accessibilityLabel("Speed")
            .accessibilityValue(VideoPlayerControls.speedLabel(player.rate))
            .accessibilityHint("Plays faster, then back to normal")
            Spacer()
            AudioSkipButton(forward: false, size: 26)
            Spacer()
            Button(action: player.togglePlayPause) {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.appSystem(size: 64))
                    .foregroundColor(.accentText)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            AudioSkipButton(forward: true, size: 26)
            Spacer()
            Button(action: player.next) {
                Image(systemName: "forward.end.fill")
                    .font(.appSystem(size: 17, weight: .semibold))
                    .frame(width: 48, height: 40)
            }
            .disabled(!player.hasNext)
            .opacity(player.hasNext ? 1 : 0.35)
            .accessibilityLabel("Next")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 28)
    }
}

/// Back 15 s or forward 30 s; the full player and the mini player.
struct AudioSkipButton: View {
    @ObservedObject private var player = MusicPlayerService.shared
    let forward: Bool
    var size: CGFloat = 17

    private var seconds: Double {
        forward ? AudioPlaybackRules.skipForwardSeconds : AudioPlaybackRules.skipBackSeconds
    }

    var body: some View {
        Button {
            player.skip(by: forward ? seconds : -seconds)
        } label: {
            Image(systemName: forward ? "goforward.\(Int(seconds))" : "gobackward.\(Int(seconds))")
                .font(.appSystem(size: size, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(forward ? "Forward \(Int(seconds)) seconds" : "Back \(Int(seconds)) seconds")
    }
}
