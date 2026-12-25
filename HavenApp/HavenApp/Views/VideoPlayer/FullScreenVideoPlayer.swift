import SwiftUI
import AVKit
import AVFoundation

// MARK: - FullScreenVideoPlayer

/// Chromeless full-screen video player for use in FeedMediaViewer.
/// Auto-plays unmuted with looping. Shows an auto-hiding control rail
/// (play/pause, time, scrubber, mute, PiP); mirror/close overlays are
/// provided by FeedMediaViewer.
struct FullScreenVideoPlayer: View {
    let url: URL
    var mimeType: String? = nil
    /// Called when PiP takes over so the presenting viewer can dismiss itself.
    var onPiPStart: (() -> Void)? = nil
    /// Someone else's player to show — the mini player's, for a live stream
    /// popped out of it. Its sound and audio session stay theirs: nothing is
    /// started, muted or handed back here. PiP works on it too, and closing
    /// PiP leaves it playing (PiPRules).
    var sharedPlayer: AVPlayer? = nil
    /// Play on a shared player, which its owner rejoins the broadcast for.
    var onSharedResume: (() -> Void)? = nil
    /// The shared player is a minimized clip, not a stream: it keeps skip,
    /// speed and the scrubber, and Minimize just closes this again.
    var sharedIsClip = false
    /// A live stream's own title, for the lock screen (L8).
    var liveTitle: String? = nil
    /// A live stream's picture, over the video until its first frame, then
    /// faded out (media engine E2: a still first, never a black box).
    var posterURL: URL? = nil

    @State private var player: AVPlayer?
    @ObservedObject private var failures = VideoPlaybackFailures.shared
    @State private var showControls: Bool = true
    @State private var hideControlsWork: DispatchWorkItem? = nil
    /// The URL failed: the note author's vault on the mesh is asked instead.
    /// The gallery passes its note down; the feed's viewer leaves it at the tap.
    @Environment(\.meshMediaNote) private var envNote
    @State private var tappedNote = MeshMediaTap.note
    @State private var meshPhase: MeshMediaPhase = .loading
    @State private var meshFile: URL? = nil
    @ObservedObject private var pipManager = PiPManager.shared
    /// The broadcast reached its end: the host stopped (livestream review S5).
    @State private var streamEnded = false
    /// Set by the viewer around the clip: swipe to seek needs a hold where
    /// a sideways swipe pages, and none while zoomed in.
    @Environment(\.videoCanPage) private var canPage
    @Environment(\.videoZoomed) private var zoomed
    /// Read after a wait: this page may be gone, or another one sliding in.
    @State private var visit = VideoPageVisit()
    /// A frame is on the layer: the poster fades.
    @State private var frameReady = false

    var body: some View {
        ZStack {
            Color.black

            if failures.hasFailed(url) && meshFile == nil && meshPhase == .meshLookup {
                MeshMediaStatusView(phase: meshPhase, video: true, onDark: true)
            } else if failures.hasFailed(url) && meshFile == nil {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.appSystem(size: 40))
                        .foregroundColor(.orange)
                    Text(meshPhase.text(video: true) ?? "Failed to load video")
                        .font(.appHeadline)
                        .foregroundColor(.white)
                }
            } else if let player = player {
                InlinePlayerLayer(player: player, videoGravity: .resizeAspect, onLayerReady: { layer in
                    PiPManager.shared.attach(layer: layer, url: url, shared: sharedPlayer != nil)
                }, keepsPlayingInBackground: sharedPlayer != nil,
                   onReadyForDisplay: showsLive ? { ready in if ready { frameReady = true } } : nil)
                .allowsHitTesting(false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsLive && !frameReady {
                    LivePosterView(url: posterURL)
                        .transition(.opacity.animation(Motion.media))
                }
                if streamEnded {
                    Text("Stream ended")
                        .font(.appHeadline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .allowsHitTesting(false)
                }
            } else if showsLive {
                LivePosterView(url: posterURL)
            } else {
                ProgressView().tint(.white)
            }

            if let player = player, showControls {
                VStack {
                    Spacer()
                    VideoControlBar(player: player, onPiP: pipAction, onInteract: scheduleAutoHide,
                                    onResumeLive: sharedPlayer != nil ? { streamEnded = false; onSharedResume?() } : isLive ? { rejoinLive() } : nil,
                                    isLive: isLive || (sharedPlayer != nil && !sharedIsClip),
                                    onMinimize: minimizeAction)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                        .background(alignment: .bottom) {
                            LinearGradient(
                                colors: [.black.opacity(0), .black.opacity(0.55)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 130)
                            .allowsHitTesting(false)
                        }
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .videoSwipeSeek(player: player, mode: VideoPlayerControls.swipeSeekMode(isLive: showsLive, canPage: canPage, zoomed: zoomed),
                        onActivity: showControlsAWhile)
        .task(id: failures.hasFailed(url)) { await rescueOverMesh() }
        .onTapGesture {
            withAnimation(Motion.fade) {
                showControls.toggle()
            }
            if showControls { scheduleAutoHide() }
        }
        .onAppear {
            visit.onScreen = true
            // Opening a new video full-screen takes over from any running PiP
            if PiPManager.shared.isPiPActive && PiPManager.shared.activeURL != url {
                PiPManager.shared.stop()
            }
            PiPManager.shared.onPiPWillStart = { onPiPStart?() }
            if let sharedPlayer {
                player = sharedPlayer
                scheduleAutoHide()
                return
            }
            VideoPlayerCache.shared.activeFullScreenURL = url
            setupPlayer()
            scheduleAutoHide()
        }
        // The page that slid in went back out: this one has its turn again.
        .onReceive(VideoPlayerCache.shared.$activeFullScreenURL) { active in
            if let active { visit.displaced = active != url; return }
            guard visit.displaced, visit.onScreen, sharedPlayer == nil else { return }
            DispatchQueue.main.async { takeTurnBack() }
        }
        #if os(iOS)
        // Back from another app: a live stream on screen carries on with the
        // broadcast. Left alone it sat paused behind the live window, and Play
        // did nothing (Logen, 2026-10-04: after watching video in another app).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard isLive, sharedPlayer == nil, let player, player.timeControlStatus != .playing,
                  VideoPlayerCache.shared.activeFullScreenURL == url else { return }
            rejoinLive()
        }
        #endif
        // Low data flipped while this window plays its own stream (E1, Tron
        // #3826). A shared player is the mini player's, which follows it itself.
        .onReceive(LightMediaMode.shared.$lowData.dropFirst().removeDuplicates()) { low in
            guard isLive, sharedPlayer == nil, let item = player?.currentItem else { return }
            LiveQuality.plan(shown: true, background: false, lowData: low).set(on: item)
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard showsLive, let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            streamEnded = true
        }
        .onDisappear {
            visit.onScreen = false
            hideControlsWork?.cancel()
            hideControlsWork = nil
            if sharedPlayer != nil {
                // Muted here, the mini player would carry on silent.
                player?.isMuted = false
                player = nil
                if !PiPManager.shared.isShowing(url) {
                    PiPManager.shared.detach(url: url)
                    PiPManager.shared.onPiPWillStart = nil
                }
                return
            }
            if let player, MusicPlayerService.shared.livePlayer === player {
                // Minimized: the mini player adopted this player and plays
                // on with it. Muting it here would silence the bar.
                self.player = nil
                PiPManager.shared.detach(url: url)
                PiPManager.shared.onPiPWillStart = nil
                VideoPlayerCache.shared.activeFullScreenURL = nil
                return
            }
            if PiPManager.shared.isPiPActive && PiPManager.shared.activeURL == url {
                // PiP owns playback now — leave the player, audio session, and
                // activeFullScreenURL to PiPManager's teardown when PiP ends.
                player = nil
                return
            }
            PiPManager.shared.detach(url: url)
            let handsBack = FullScreenTurn.handsBack(active: VideoPlayerCache.shared.activeFullScreenURL, mine: url)
            if handsBack {
                PiPManager.shared.onPiPWillStart = nil
                VideoPlayerCache.shared.activeFullScreenURL = nil
            }
            // The feed card shares this player: back to 1×, and the lock
            // screen goes back to the music.
            if let player {
                player.defaultRate = 1
                VideoNowPlaying.shared.end(player: player)
            }
            // Restore standard inline muted play
            player?.isMuted = true
            player = nil
            // Restore audio session to allow mixing with background music,
            // unless the next page is playing.
            if handsBack { AudioSessionManager.shared.enableMixingWithOthers() }
        }
    }

    private var isLive: Bool { url.pathExtension.lowercased() == "m3u8" }
    /// A stream, ours or the mini player's.
    private var showsLive: Bool { isLive || (sharedPlayer != nil && !sharedIsClip) }

    /// The lock screen's line: the stream's title live, "Video" for a clip.
    /// A live stream shared from the mini player keeps the music player's own.
    private var nowPlayingTitle: String {
        VideoPlayerControls.nowPlayingTitle(isLive: isLive, streamTitle: liveTitle)
    }

    /// Lock-screen Play on a live stream rejoins the broadcast, as the
    /// player's own Play does; a bare play() sat on a stale buffer (L8).
    private var liveResume: (@MainActor (AVPlayer) -> Void)? {
        guard isLive else { return nil }
        let url = url
        return { VideoPlaybackService.shared.rejoinLive($0, sourceURL: url) }
    }

    /// The player is ready. Closed while it was being prepared: nothing
    /// plays and the lock screen is not taken by a clip that is gone (Tron,
    /// #2255). Another page has the turn: kept, and plays when it comes back.
    private func show(_ prepared: AVPlayer) {
        switch FullScreenTurn.ready(onScreen: visit.onScreen,
                                    isMine: VideoPlayerCache.shared.activeFullScreenURL == url) {
        case .standDown: standDown(prepared)
        case .wait: player = prepared
        case .play:
            player = prepared
            if !prepared.isMuted { VideoPlayerCache.shared.pauseOthers(than: prepared) }
            prepared.play()
            VideoNowPlaying.shared.begin(player: prepared, title: nowPlayingTitle, isLive: isLive, resume: liveResume)
        }
    }

    private func takeTurnBack() {
        guard visit.onScreen, sharedPlayer == nil, VideoPlayerCache.shared.activeFullScreenURL == nil else { return }
        VideoPlayerCache.shared.activeFullScreenURL = url
        PiPManager.shared.onPiPWillStart = { onPiPStart?() }
        guard let player else { return }
        AudioSessionManager.shared.enablePlayback()
        player.isMuted = false
        show(player)
    }

    /// The player came back after close with full-screen sound policy
    /// applied: put it back as the feed card's (muted), and give other apps
    /// their audio back unless another full-screen clip or PiP owns it now
    /// (Tron, #2255 follow-up).
    private func standDown(_ prepared: AVPlayer) {
        // Closed and opened again: the new page has this same player.
        guard VideoPlayerCache.shared.activeFullScreenURL != url else { return }
        prepared.isMuted = true
        guard VideoPlayerCache.shared.activeFullScreenURL == nil else { return }
        #if os(iOS)
        guard !PiPManager.shared.isPiPActive else { return }
        #endif
        AudioSessionManager.shared.enableMixingWithOthers()
    }


    /// Minimize, like a live stream's: the clip's sound goes on in the mini
    /// player. Needs a way to close the viewer (`onPiPStart`); live streams
    /// have their own button in their window.
    private var minimizeAction: (() -> Void)? {
        // A decrypted DM file stays out of the bar: it would outlive Delete
        // Account, Clear Cache and switching accounts.
        guard let close = onPiPStart, !isLive, !DMFileTransfer.isOpenedFile(url) else { return nil }
        if sharedPlayer != nil { return sharedIsClip ? close : nil }
        return { minimize(then: close) }
    }

    /// Hands the clip to the mini player at the time it is at now, and goes
    /// quiet in the same step so it never plays twice. A new item on the
    /// mini player's own player, from the asset playing here: a cached or
    /// mesh-rescued file plays on with nothing downloaded again.
    private func minimize(then close: () -> Void) {
        guard let player, let item = player.currentItem else { return }
        let playing = (item.asset as? AVURLAsset)?.url ?? meshFile ?? url
        guard !DMFileTransfer.isOpenedFile(playing) else { return }
        let time = CMTimeGetSeconds(player.currentTime())
        // PiP on this clip would play under the mini player.
        if PiPManager.shared.isShowing(url) { PiPManager.shared.stop() }
        player.pause()
        player.isMuted = true
        player.defaultRate = 1
        // The lock screen goes back to the music player, which takes it next.
        VideoNowPlaying.shared.end(player: player)
        let author = (envNote ?? tappedNote).flatMap { NostrService.shared.profiles[$0.author] }
        MusicPlayerService.shared.playVideo(
            asset: item.asset, url: playing,
            mimeOverride: VideoPlaybackService.shared.mimeOverride(for: url), at: time, duration: CMTimeGetSeconds(item.duration),
            title: VideoPlayerControls.nowPlayingTitle(isLive: false, streamTitle: nil), artist: author?.bestName ?? "Nostr Vault",
            artworkURL: author?.pictureURL
        )
        close()
    }

    private func rejoinLive() {
        guard let player else { return }
        streamEnded = false
        VideoPlaybackService.shared.rejoinLive(player, sourceURL: url)
    }

    /// Non-nil when this device can do PiP; a tap before the player is ready
    /// starts PiP as soon as it is (PiPManager.start).
    private var pipAction: (() -> Void)? {
        guard PiPRules.showsButton(supported: PiPManager.isSupported) else { return nil }
        return { PiPManager.shared.start() }
    }

    /// A slide to seek shows the controls, so the scrubber follows it.
    private func showControlsAWhile() {
        if !showControls { withAnimation(Motion.fade) { showControls = true } }
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        hideControlsWork?.cancel()
        let work = DispatchWorkItem {
            guard player?.timeControlStatus == .playing else { return }
            withAnimation(Motion.fade) {
                showControls = false
            }
        }
        hideControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    /// The URL's ladder ran out: read the video from the note author's vault
    /// on the mesh, then play that file.
    private func rescueOverMesh() async {
        let note = envNote ?? tappedNote
        guard sharedPlayer == nil, failures.hasFailed(url), meshFile == nil, note != nil else { return }
        let file = await MediaCacheService.shared.meshVideoFile(url: url, note: note, onLookup: { meshPhase = .meshLookup })
        guard let file else {
            meshPhase = .failed(after: meshPhase, meshOnly: MediaCacheService.isMeshOnly(url))
            return
        }
        meshFile = file
        let meshPlayer = await VideoPlaybackService.shared.preparedPlayer(for: file, mimeHint: mimeType, intent: .fullScreen)
        show(meshPlayer)
    }

    private func setupPlayer() {
        Task { @MainActor in
            // The service resolves source + MIME, applies full-screen (unmuted,
            // audio takeover) policy, and recovers from item failures internally.
            let cachedPlayer = await VideoPlaybackService.shared.preparedPlayer(
                for: url, mimeHint: mimeType, intent: .fullScreen
            )
            show(cachedPlayer)
        }
    }
}
