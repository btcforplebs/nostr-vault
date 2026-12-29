import SwiftUI
import AVKit

struct AudioPlayerView: View {
    let url: URL
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var progress: Double = 0.0
    @State private var duration: Double = 0.0
    /// The slider is held, or its jump hasn't landed: the clock leaves it alone.
    @State private var isScrubbing = false
    
    // Timer to update scrub bar
    let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    
    var body: some View {
        VStack(spacing: 20) {
            // Big Audio Icon
            Image(systemName: "waveform.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 150, height: 150)
                .foregroundColor(.accentText)
                .shadow(color: .havenPurple.opacity(0.3), radius: 10, x: 0, y: 5)
            
            // Audio info
            VStack(spacing: 4) {
                Text(url.lastPathComponent)
                    .font(.appHeadline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal)
                
                Text(url.pathExtension.isEmpty ? "Audio File" : url.pathExtension.uppercased())
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            }
            
            // Scrubber
            VStack(spacing: 8) {
                Slider(value: $progress, in: 0...(duration > 0 ? duration : 1), onEditingChanged: { editing in
                    if editing { isScrubbing = true } else { jump(to: progress) }
                })
                .accentColor(.havenPurple)
                
                HStack {
                    Text(formatTime(progress))
                    Spacer()
                    Text(formatTime(duration))
                }
                .font(.appCaption2.monospacedDigit())
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 40)
            
            // Controls
            HStack(spacing: 30) {
                Button(action: {
                    seek(seconds: -15)
                }) {
                    Image(systemName: "gobackward.15")
                        .font(.appSystem(size: 24))
                }
                .buttonStyle(.plain)
                
                Button(action: togglePlayPause) {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.appSystem(size: 60))
                        .foregroundColor(.accentText)
                }
                .buttonStyle(.plain)
                
                Button(action: {
                    seek(seconds: 15)
                }) {
                    Image(systemName: "goforward.15")
                        .font(.appSystem(size: 24))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(30)
        .background(Color.platformControlBackground.opacity(0.8))
        .cornerRadius(20)
        .shadow(radius: 10)
        .onAppear {
            setupPlayer()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
        .onReceive(timer) { _ in
            guard let player = player else { return }
            if isPlaying && !isScrubbing {
                progress = player.currentTime().seconds
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: DispatchQueue.main)) { note in
            guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            isPlaying = false
            if !isScrubbing { progress = duration }
        }
    }
    
    private func setupPlayer() {
        // A `.fips` vault is reachable only over the mesh: a cached copy or nothing.
        let playable: URL
        if MediaCacheService.isMeshOnly(url) {
            guard let local = MediaCacheService.shared.preparePlayableURL(for: url) else { return }
            playable = local
        } else {
            playable = url
        }
        let newPlayer = AVPlayer(url: playable)
        
        // Use KVO to get duration as soon as it's ready
        Task {
            if let duration = try? await newPlayer.currentItem?.asset.load(.duration) {
                await MainActor.run {
                    self.duration = duration.seconds.isFinite ? duration.seconds : 0
                }
            }
        }
        
        // Auto-play
        newPlayer.play()
        self.player = newPlayer
        self.isPlaying = true
    }
    
    private func togglePlayPause() {
        guard let player = player else { return }
        
        if isPlaying {
            player.pause()
        } else {
            if VideoPlayerControls.startsOver(current: player.currentTime().seconds, duration: duration) { jump(to: 0) }
            player.play()
        }
        isPlaying.toggle()
    }
    
    private func seek(seconds: Double) {
        guard let player = player else { return }
        let currentTime = player.currentTime().seconds
        jump(to: VideoPlayerControls.skipTarget(current: currentTime, by: seconds, duration: duration))
    }

    private func jump(to seconds: Double) {
        progress = seconds
        guard let player else { isScrubbing = false; return }
        isScrubbing = true
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { finished in
            // A newer jump took over: that one lets go of the slider.
            if finished { DispatchQueue.main.async { isScrubbing = false } }
        }
    }
    
    private func formatTime(_ seconds: Double) -> String { VideoPlayerControls.clock(seconds) }
}
