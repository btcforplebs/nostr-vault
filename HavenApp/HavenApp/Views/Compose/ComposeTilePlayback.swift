import SwiftUI
import AVFoundation

// MARK: - Playback

/// The strip's one player. Starting an item stops whichever was playing, so
/// only one plays at a time. The strip stops it when the composer closes or
/// posts, and when the playing item is removed or dragged.
@MainActor
final class ComposeTilePlayback: ObservableObject {
    @Published private(set) var playingID: UUID?
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    private(set) var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    func toggle(_ id: UUID, url: URL) {
        if playingID == id, let player {
            if isPlaying { player.pause() } else { AudioSessionManager.shared.enablePlayback(); player.play() }
            isPlaying.toggle()
            return
        }
        stop()
        guard let playable = Self.playable(url) else { return }
        AudioSessionManager.shared.enablePlayback()
        let newPlayer = AVPlayer(url: playable)
        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: newPlayer.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        player = newPlayer
        playingID = id
        elapsed = 0
        duration = 0
        isPlaying = true
        newPlayer.play()
    }

    /// Stops `id` if it is the one playing (it was removed or dragged).
    func stop(_ id: UUID) {
        if playingID == id { stop() }
    }

    func stop() {
        guard let player else { return }
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        self.player = nil
        playingID = nil
        isPlaying = false
        elapsed = 0
        duration = 0
        AudioSessionManager.shared.enableMixingWithOthers()
    }

    private func tick(_ time: CMTime) {
        elapsed = time.seconds.isFinite ? time.seconds : 0
        if let d = player?.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
    }

    /// Back to the start and paused, ready to play again.
    private func reachedEnd() {
        player?.seek(to: .zero)
        isPlaying = false
        elapsed = 0
        // Let music the clip paused come back; Play asks for playback again.
        AudioSessionManager.shared.enableMixingWithOthers()
    }

    /// A `.fips` vault is reachable only over the mesh: a cached copy or nothing.
    private static func playable(_ url: URL) -> URL? {
        guard !url.isFileURL, MediaCacheService.isMeshOnly(url) else { return url }
        return MediaCacheService.shared.preparePlayableURL(for: url)
    }
}
