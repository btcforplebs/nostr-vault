import SwiftUI
import AVKit
import AVFoundation

// MARK: - VideoShimmerPlaceholder

/// Animated shimmer placeholder shown while a video thumbnail is loading.
/// Provides visual feedback that content is incoming rather than a blank grey frame.
private struct VideoShimmerPlaceholder: View {
    @State private var phase: CGFloat = -1.0

    var body: some View {
        ZStack {
            Color.platformTertiaryGroupedBackground

            // Subtle gradient shimmer sweep
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0), location: max(0, min(1, phase - 0.3))),
                    .init(color: .white.opacity(0.06), location: max(0, min(1, phase))),
                    .init(color: .white.opacity(0), location: max(0, min(1, phase + 0.3)))
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Centered video icon so user knows this is a video
            Image(systemName: "video.fill")
                .font(.appSystem(size: 24))
                .foregroundColor(.white.opacity(0.25))
        }
        .onAppear {
            // No sweep at all under Reduce Motion — leaving `phase` at its
            // initial value keeps a plain, static placeholder rather than one
            // frozen partway through a gradient sweep.
            guard let loop = Motion.ambientPulse else { return }
            withAnimation(loop) { phase = 2.0 }
        }
    }
}

// MARK: - InlineFeedVideoPlayer

/// Lightweight inline video player for feed cards and DM tiles.
/// - Never plays by itself (MediaPolicy.videosAutoplay, Logen 84f52f3e): the
///   clip loads ahead and shows its first frame; a tap plays it, or opens it
///   full screen when `playsOnTap` is off.
/// - A cover (the note's poster, else a frame read by byte range) stays over
///   the layer until the layer has drawn a frame, so it never starts black
///   (Ted RESEARCH/NV_APPLE_VIDEO_BLACK_START_2026_12_12.md).
/// - Loops; pauses when scrolled off-screen.
struct InlineFeedVideoPlayer: View {
    let url: URL
    /// The note's imeta poster, the first cover.
    var poster: URL? = nil
    /// Plays as soon as it can: the user already tapped the still.
    var startsPlaying: Bool = false
    /// A tap on the paused clip plays it here; otherwise every tap is `onTap`.
    var playsOnTap: Bool = false
    /// Called when the user taps the video body (excluding the mute button).
    var onTap: (() -> Void)? = nil
    /// Reports the video's aspect ratio (width / height) once a frame is known,
    /// so the container can size it to its natural shape.
    var onAspectRatio: ((CGFloat) -> Void)? = nil
    @ObservedObject private var cache = VideoPlayerCache.shared
    @State private var player: AVPlayer?
    /// Read after a wait: scrolled away by then, nothing starts.
    @State private var visit = VideoPageVisit()
    @State private var isMuted: Bool = true
    @State private var isPlaying: Bool = false
    @ObservedObject private var failures = VideoPlaybackFailures.shared
    @State private var thumbnail: PlatformImage? = nil
    /// The layer has drawn a frame (`isReadyForDisplay`); until then the cover
    /// or the shimmer shows and the black layer is hidden.
    @State private var frameShown: Bool = false
    @State private var deferredSetup: DispatchWorkItem? = nil
    /// The URL failed: the note author's vault on the mesh is asked instead.
    @Environment(\.meshMediaNote) private var meshNote
    @State private var meshPhase: MeshMediaPhase = .loading
    @State private var meshFile: URL? = nil
    /// The inline layer, for the PiP button (PiPManager.startInline). A plain
    /// box, not @State: storing it re-ran this whole body on every return.
    @State private var layerHold = InlineLayerHold()
    /// The time pill, buttons and progress line. While the clip plays they
    /// fade out 3 s after play or the last touch; a tap on the clip brings
    /// them back. Paused, they stay up (Logen 63bd0950).
    @State private var controlsShown: Bool = true
    @State private var hideControlsWork: DispatchWorkItem? = nil

    private var overlayVisible: Bool { controlsShown }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.platformTertiaryGroupedBackground

                if failures.hasFailed(url) && meshFile == nil {
                    // Show thumbnail with play overlay on error
                    if let thumb = thumbnail { cover(thumb, in: geo.size) }
                    if meshPhase == .loading {
                        playGlyph(size: 36)
                    } else {
                        MeshMediaStatusView(phase: meshPhase, video: true)
                    }
                } else if let player = player {
                    ZStack {
                        if cache.activeFullScreenURL != url {
                            InlinePlayerLayer(player: player, onLayerReady: { [layerHold] layer in
                                layerHold.layer = layer
                            }, onReadyForDisplay: { ready in
                                if ready != frameShown { withAnimation(ready ? Motion.fade : nil) { frameShown = ready } }
                            })
                                .frame(width: geo.size.width, height: geo.size.height)
                                // Never the bare black layer: hidden until it has a frame.
                                .opacity(frameShown ? 1 : 0)
                                .allowsHitTesting(false) // Let touches fall through natively for seamless swiping and tapping!
                                .onReceive(player.publisher(for: \.timeControlStatus)) { status in
                                    isPlaying = status != .paused
                                }
                        } else if let thumb = thumbnail {
                            // Detached for full-screen: render static thumbnail
                            cover(thumb, in: geo.size)
                        }

                        // The cover stays until the layer has drawn: frame to frame, never to black.
                        if !frameShown && cache.activeFullScreenURL != url {
                            if let thumb = thumbnail {
                                cover(thumb, in: geo.size).transition(.opacity)
                            } else {
                                VideoShimmerPlaceholder()
                            }
                        }

                        // Paused (nothing autoplays): a play mark, also on a DM tile whose tap opens it full screen.
                        if !isPlaying {
                            playGlyph(size: 44).allowsHitTesting(false)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { bodyTapped() }
                    // The player knows the shape (rotation applied) as soon as
                    // it can play; the frame grab may wait on a full download.
                    .onReceive(player.publisher(for: \.currentItem?.presentationSize)) { size in
                        if let size, let ratio = FeedVideoShape.ratio(of: size) { onAspectRatio?(ratio) }
                    }
                } else {
                    // Loading — show thumbnail if ready, otherwise shimmer placeholder
                    if let thumb = thumbnail {
                        cover(thumb, in: geo.size)
                    } else {
                        VideoShimmerPlaceholder()
                    }
                }

                // Bottom controls: mute button + scrubber
                VStack(spacing: 0) {
                    Spacer()
                    HStack(spacing: 0) {
                        // How long the clip is, counting down while it plays.
                        if let player {
                            InlineTimeLeftPill(player: player)
                                .padding(8)
                        }
                        Spacer()
                        if PiPRules.showsButton(supported: PiPManager.isSupported), player != nil {
                            Button(action: { touchedControls(); startPiP() }) {
                                Image(systemName: "pip.enter")
                                    .font(.appSystem(size: 14, weight: .medium))
                                    .foregroundColor(.white)
                                    .padding(8)
                                    .background(Circle().fill(Color.black.opacity(0.6)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Picture in Picture")
                            .padding(.vertical, 8)
                        }
                        // Says out loud what a tap on the clip already does.
                        if let onTap, player != nil {
                            Button(action: { touchedControls(); onTap() }) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.appSystem(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(8)
                                    .background(Circle().fill(Color.black.opacity(0.6)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open full screen")
                            .padding(.leading, 8)
                            .padding(.vertical, 8)
                        }
                        Button(action: { touchedControls(); toggleMute() }) {
                            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.appSystem(size: 14, weight: .medium))
                                .foregroundColor(.white)
                                .padding(8)
                                .background(Circle().fill(Color.black.opacity(0.6)))
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                    }
                    if let player = player {
                        VideoScrubber(player: player, onScrub: touchedControls)
                            .padding(.horizontal, 4)
                            .padding(.bottom, 4)
                    }
                }
                // Hidden, a tap falls through to the clip and brings them back.
                .opacity(overlayVisible ? 1 : 0)
                .allowsHitTesting(overlayVisible)
                .accessibilityHidden(!overlayVisible)
            }
            .clipped()
            .onChange(of: isPlaying) { _, playing in
                if playing {
                    // A loop's seek back to the start pauses for a moment:
                    // controls already faded stay faded.
                    if controlsShown { scheduleControlsHide() } else { hideControlsWork?.cancel() }
                } else {
                    // Paused: the controls come back and stay up, unless it
                    // plays again at once (a loop).
                    hideControlsWork?.cancel()
                    let work = DispatchWorkItem {
                        guard !isPlaying else { return }
                        withAnimation(Motion.fade) { controlsShown = true }
                    }
                    hideControlsWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + InlineVideoControls.pauseSettle, execute: work)
                }
            }
            .task(id: failures.hasFailed(url)) { await rescueOverMesh() }
            .onAppear {
                visit.onScreen = true
                if geo.size.width > 50 {
                    if player == nil {
                        loadCover()
                        // Defer player setup by 300ms so fast-scrolling
                        // never triggers AVPlayer creation
                        let work = DispatchWorkItem { [self] in
                            if self.player == nil {
                                self.setupPlayer()
                            }
                        }
                        deferredSetup = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
                    } else if isStale {
                        setupPlayer()
                    } else if let player {
                        // Back on screen: it waits for a tap again (nothing autoplays).
                        VideoPlaybackService.shared.setMuted(isMuted, on: player)
                    }
                }
            }
            .onDisappear {
                visit.onScreen = false
                deferredSetup?.cancel()
                deferredSetup = nil
                hideControlsWork?.cancel()
                hideControlsWork = nil
                controlsShown = true
                // In picture-in-picture it plays on in its window.
                if VideoPlayerCache.shared.activeFullScreenURL != url && !PiPManager.shared.isShowing(url) {
                    player?.pause()
                    isPlaying = false
                    // Restore mixing mode when video leaves screen (in case it was unmuted)
                    if !isMuted {
                        if let player {
                            VideoPlaybackService.shared.setMuted(true, on: player)
                        }
                        isMuted = true
                    }
                }
            }
        }
    }

    /// The cover drawn the way the layer draws the video (whole, on black),
    /// so nothing jumps when the first frame replaces it.
    private func cover(_ image: PlatformImage, in size: CGSize) -> some View {
        ZStack {
            Color.black
            Image(platformImage: image)
                .resizable()
                .scaledToFit()
        }
        .frame(width: size.width, height: size.height)
    }

    private func playGlyph(size: CGFloat) -> some View {
        Image(systemName: "play.circle.fill")
            .font(.appSystem(size: size))
            .foregroundColor(.white.opacity(0.85))
            .shadow(color: .black.opacity(0.5), radius: 4)
    }

    /// A tap on the paused clip plays it (when it may); on a playing clip
    /// whose controls have faded, it brings them back; otherwise `onTap`.
    private func bodyTapped() {
        if isPlaying && !controlsShown {
            touchedControls()
        } else if playsOnTap && !isPlaying, let player {
            if isStale { return setupPlayer(tapped: true) }
            // A tap on play is a choice to watch: it plays with sound.
            isMuted = false
            VideoPlaybackService.shared.setMuted(false, on: player)
            player.play()
            isPlaying = true
        } else {
            onTap?()
        }
    }

    /// The controls show, and fade again 3 s later if it is still playing.
    private func touchedControls() {
        if !controlsShown { withAnimation(Motion.fade) { controlsShown = true } }
        scheduleControlsHide()
    }

    private func scheduleControlsHide() {
        hideControlsWork?.cancel()
        let work = DispatchWorkItem {
            guard isPlaying else { return }
            withAnimation(Motion.fade) { controlsShown = false }
        }
        hideControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + InlineVideoControls.hideAfter, execute: work)
    }

    /// The PiP button: this video in picture-in-picture, with sound.
    private func startPiP() {
        guard let player, let playerLayer = layerHold.layer else { return }
        isMuted = false
        PiPManager.shared.startInline(layer: playerLayer, url: url, player: player)
    }

    private func toggleMute() {
        isMuted.toggle()
        if let player {
            VideoPlaybackService.shared.setMuted(isMuted, on: player, starts: isPlaying)
        }
    }

    /// The cover: the note's poster first (small, usually there before the
    /// player), else a frame read by byte range. Never the whole clip just
    /// for a still (MediaPolicy; the player reads the clip itself).
    private func loadCover() {
        if let cached = MediaCacheService.shared.memoryThumbnail(for: url) {
            thumbnail = cached
            return
        }
        let url = self.url, poster = self.poster
        Task {
            var image: PlatformImage?
            if let poster, let data = await MediaCacheService.shared.fetchData(url: poster) {
                image = await ImageDownsampler.downsample(data: data, maxDimension: 800)
            }
            if image == nil {
                image = await MediaCacheService.shared.generateThumbnail(for: url, allowFullDownload: false)
            }
            guard let thumb = image else { return }
            await MainActor.run {
                withAnimation(Motion.fade) {
                    self.thumbnail = thumb
                }
                let size = thumb.size
                if size.width > 0, size.height > 0 {
                    onAspectRatio?(size.width / size.height)
                }
            }
        }
    }

    /// The URL's ladder ran out: read the video from the note author's vault
    /// on the mesh, then play that file.
    private func rescueOverMesh() async {
        guard failures.hasFailed(url), meshFile == nil, meshNote != nil else { return }
        meshPhase = .loading
        let file = await MediaCacheService.shared.meshVideoFile(url: url, note: meshNote, onLookup: { meshPhase = .meshLookup })
        guard let file else {
            meshPhase = .failed(after: meshPhase, meshOnly: MediaCacheService.isMeshOnly(url))
            return
        }
        meshFile = file
        let meshPlayer = await VideoPlaybackService.shared.preparedPlayer(for: file, intent: .inline)
        meshPlayer.isMuted = isMuted
        let wasPlaying = isPlaying || startsPlaying
        player?.pause()
        player = meshPlayer
        if wasPlaying && visit.onScreen {
            meshPlayer.play()
            isPlaying = true
        }
    }

    /// Newer clips pushed this one's player out: it would stop at its last frame.
    private var isStale: Bool {
        guard let player, meshFile == nil else { return false }
        return !VideoPlayerCache.shared.isCurrent(player, for: url)
    }

    private func setupPlayer(tapped: Bool = false) {
        Task { @MainActor in
            // The service resolves source + MIME, applies inline (muted, mixing)
            // policy, and recovers from item failures internally. A paused
            // player still loads the clip's start and draws its first frame.
            let cachedPlayer = await VideoPlaybackService.shared.preparedPlayer(for: url, intent: .inline)
            cachedPlayer.isMuted = isMuted
            self.player = cachedPlayer
            if (startsPlaying || tapped) && visit.onScreen {
                // The user tapped the still to play it: with sound.
                isMuted = false
                VideoPlaybackService.shared.setMuted(false, on: cachedPlayer)
                cachedPlayer.play()
                isPlaying = true
            }
        }
    }
}

/// Whether a video's view is on screen now, for work that waited.
final class VideoPageVisit {
    var onScreen = false
    /// Full screen: another page has the turn.
    var displaced = false
}

enum InlineVideoControls {
    /// Seconds the controls stay up on a playing clip after play or a touch.
    static let hideAfter: TimeInterval = 3.0
    /// A pause this short is a loop restarting, not the clip stopping.
    static let pauseSettle: TimeInterval = 0.4
}

/// "0:42" on a dark pill, counting down. Hidden for live streams and until
/// the clip's length is known.
private struct InlineTimeLeftPill: View {
    let player: AVPlayer
    @State private var label: String?
    /// The token plus the player that issued it: a mesh rescue swaps
    /// `player` under this view, and the token must go back to the old one.
    @State private var observer: (player: AVPlayer, token: Any)?

    var body: some View {
        // Always in the tree, only hidden: an empty view never appears, and
        // then the clock would never start.
        Text(label ?? "0:00")
            .font(.appSystem(size: 11, weight: .semibold).monospacedDigit())
            .foregroundColor(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.6)))
            .opacity(label == nil ? 0 : 1)
            .accessibilityLabel(label.map { "\($0) left" } ?? "")
            .accessibilityHidden(label == nil)
            .onAppear(perform: start)
        .onDisappear(perform: stop)
        .onChange(of: ObjectIdentifier(player)) { _, _ in
            stop()
            start()
        }
    }

    private func start() {
        guard observer == nil else { return }
        update()
        let player = player
        let token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { _ in
            update()
        }
        observer = (player, token)
    }

    private func update() {
        let duration = player.currentItem.map { CMTimeGetSeconds($0.duration) } ?? .nan
        label = VideoTimeLeft.label(elapsed: CMTimeGetSeconds(player.currentTime()), duration: duration)
    }

    private func stop() {
        if let observer { observer.player.removeTimeObserver(observer.token) }
        observer = nil
    }
}

/// Holds the inline player's layer without redrawing the view when it changes.
final class InlineLayerHold {
    weak var layer: AVPlayerLayer?
}
