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
    /// The item whose file is being read over the mesh before it can play.
    @Published private(set) var loadingID: UUID?
    /// The item that could not be played: only on the mesh, and the mesh
    /// did not have it (or there was nothing to ask). Cleared by the next Play.
    @Published private(set) var unavailableID: UUID?
    private(set) var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var pauseWatch: PlayerPauseWatch?
    private var fetchTask: Task<Void, Never>?

    /// - Parameter meshNote: who posted it and its hash, so a `.fips` clip
    ///   that is not cached here can be read over the mesh; nil skips that.
    func toggle(_ id: UUID, url: URL, meshNote: MeshMediaNote? = nil) {
        if playingID == id, let player {
            if isPlaying { player.pause() } else { AudioSessionManager.shared.enablePlayback(); player.play() }
            isPlaying.toggle()
            return
        }
        // A second tap while it loads gives up on it.
        if loadingID == id { stop(); return }
        stop()
        unavailableID = nil
        let isMeshOnly = MediaCacheService.isMeshOnly(url)
        let cached = isMeshOnly && !url.isFileURL ? MediaCacheService.shared.preparePlayableURL(for: url) : nil
        switch ComposeTileSource.resolve(url: url, isMeshOnly: isMeshOnly, cached: cached, canFetch: meshNote != nil) {
        case .ready(let playable):
            start(id, playable)
        case .unavailable:
            unavailableID = id
        case .fetchOverMesh:
            loadingID = id
            fetchTask = Task { [weak self] in
                let file = await MediaCacheService.shared.meshVideoFile(url: url, note: meshNote)
                guard let self, !Task.isCancelled, self.loadingID == id else { return }
                self.loadingID = nil
                self.fetchTask = nil
                if let file { self.start(id, file) } else { self.unavailableID = id }
            }
        }
    }

    private func start(_ id: UUID, _ playable: URL) {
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
        // A call, Siri or another app pausing it turns the tile back to Play.
        pauseWatch = PlayerPauseWatch(newPlayer) { [weak self] player, playing in
            MainActor.assumeIsolated {
                guard let self, player === self.player else { return }
                self.isPlaying = playing
            }
        }
        player = newPlayer
        playingID = id
        elapsed = 0
        duration = 0
        isPlaying = true
        newPlayer.play()
    }

    /// Stops `id` if it is the one playing or loading (it was removed or dragged).
    func stop(_ id: UUID) {
        if playingID == id || loadingID == id { stop() }
        if unavailableID == id { unavailableID = nil }
    }

    func stop() {
        fetchTask?.cancel()
        fetchTask = nil
        loadingID = nil
        guard let player else { return }
        player.pause()
        pauseWatch?.invalidate()
        pauseWatch = nil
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
}
