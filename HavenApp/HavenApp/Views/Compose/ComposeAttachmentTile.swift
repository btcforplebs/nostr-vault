import SwiftUI
import AVKit
import UniformTypeIdentifiers

/// One tile in the composer's media strip: the picture (or a video or audio
/// item that plays right in the tile), its place in the post order, the ✕,
/// and the upload ring or Retry.
///
/// Corners: ✕ top right, position number bottom left, play/pause bottom
/// right. The upload ring keeps the middle, so a video can play from its
/// local file while it is still going up.
struct ComposeAttachmentTile: View {
    let attachment: ComposeView.Attachment
    /// 1-based place in the post order.
    let position: Int
    let count: Int
    let side: CGFloat
    @ObservedObject var playback: ComposeTilePlayback
    let onRemove: () -> Void
    let onRetry: () -> Void
    /// -1 = one place left (earlier in the post), +1 = one place right.
    let onMove: (Int) -> Void
    /// "Move to cursor", offered once the link is in the text.
    let onMoveToCaret: (() -> Void)?

    private var isVideo: Bool { attachment.isVideo }
    private var isAudio: Bool { attachment.type.conforms(to: .audio) }
    /// The local file before the upload, the link after it.
    private var playableURL: URL? { (isVideo || isAudio) ? (attachment.fileURL ?? attachment.url) : nil }
    private var isCurrent: Bool { playback.playingID == attachment.id }
    private var isPlaying: Bool { isCurrent && playback.isPlaying }
    private var kindName: String { isVideo ? "Video" : isAudio ? "Audio" : "Photo" }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            media
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.appSystem(size: 20))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .padding(4)
            .help("Remove")
            .accessibilityLabel("Remove \(kindName.lowercased()) \(position)")
        }
        .overlay {
            AttachmentUploadBadge(state: attachment.upload, retry: onRetry)
        }
        .overlay(alignment: .bottomLeading) { positionBadge }
        .overlay(alignment: .bottomTrailing) {
            if playableURL != nil { playButton }
        }
        .overlay(alignment: .bottom) {
            if isCurrent, playback.duration > 0 { progressBar }
        }
        // Drag and the context menu on the same view, so a long press that
        // moves lifts the tile and one that holds still opens the menu.
        .draggable(ComposeAttachmentDrag(id: attachment.id)) {
            ComposeAttachmentDragPreview(attachment: attachment, side: side * 0.75)
        }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kindName) \(position) of \(count)")
        .accessibilityAction(named: "Move left") { if position > 1 { onMove(-1) } }
        .accessibilityAction(named: "Move right") { if position < count { onMove(1) } }
        .accessibilityAction(named: "Remove") { onRemove() }
    }

    // MARK: Media

    @ViewBuilder
    private var media: some View {
        if isVideo, isCurrent, let player = playback.player {
            TilePlayerLayer(player: player)
                .background(Color.black)
                .contentShape(Rectangle())
                .onTapGesture { toggle() }
        } else if isAudio {
            audioFace
        } else if let thumbnail = attachment.thumbnail {
            Image(platformImage: thumbnail).resizable().scaledToFill()
        } else if let data = attachment.data, attachment.isAnimatable {
            AnimatedThumbnail(data: data)
        } else if let data = attachment.data, let img = PlatformImage(data: data) {
            Image(platformImage: img).resizable().scaledToFill()
        } else if let url = attachment.url, attachment.data == nil, attachment.fileURL == nil {
            relayThumbnail(url: url)
        } else {
            placeholder(systemImage: isVideo ? "video.fill" : "doc.fill")
        }
    }

    /// Already hosted (picked from the relay or restored on edit): drawn from
    /// its link, the way the picker grid draws it.
    @ViewBuilder
    private func relayThumbnail(url: URL) -> some View {
        if isVideo {
            VideoThumbnailView(url: url, mimeType: attachment.type.preferredMIMEType)
        } else if attachment.type.conforms(to: .gif) {
            AnimatedThumbnail(url: url)
        } else {
            RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 240, height: 240))
        }
    }

    private func placeholder(systemImage: String) -> some View {
        ZStack {
            Color.platformSecondaryGroupedBackground
            Image(systemName: systemImage)
                .font(.appTitle)
                .foregroundColor(Color.accentText.opacity(0.8))
        }
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.havenPurple.opacity(0.3), lineWidth: 1))
    }

    private var audioFace: some View {
        ZStack {
            Color.platformSecondaryGroupedBackground
            VStack(spacing: 6) {
                Image(systemName: isPlaying ? "waveform" : "waveform.circle.fill")
                    .font(.appSystem(size: 34))
                    .foregroundColor(.accentText)
                    .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                Text(VideoPlayerControls.clock(isCurrent ? playback.elapsed : 0))
                    .font(.appCaption2.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.havenPurple.opacity(0.3), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
    }

    // MARK: Corners

    private var positionBadge: some View {
        Text("\(position)")
            .font(.appSystem(size: 12, weight: .bold))
            .monospacedDigit()
            .foregroundColor(.white)
            .frame(minWidth: 20, minHeight: 20)
            .background(Circle().fill(Color.black.opacity(0.6)))
            .padding(6)
            .accessibilityHidden(true)
    }

    private var playButton: some View {
        Button(action: toggle) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.appSystem(size: 13, weight: .bold))
                .foregroundColor(.white)
                .offset(x: isPlaying ? 0 : 1)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.black.opacity(0.55)))
        }
        .buttonStyle(.plain)
        .padding(4)
        .help(isPlaying ? "Pause" : "Play")
        .accessibilityLabel(isPlaying ? "Pause \(kindName.lowercased()) \(position)" : "Play \(kindName.lowercased()) \(position)")
    }

    private var progressBar: some View {
        GeometryReader { geo in
            Capsule()
                .fill(Color.white)
                .frame(width: max(2, geo.size.width * min(1, playback.elapsed / playback.duration)), height: 3)
        }
        .frame(height: 3)
        .padding(.horizontal, 10)
        .padding(.bottom, 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var menu: some View {
        if playableURL != nil {
            Button(action: toggle) {
                Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause" : "play")
            }
        }
        Button { onMove(-1) } label: { Label("Move left", systemImage: "arrow.left") }
            .disabled(position <= 1)
        Button { onMove(1) } label: { Label("Move right", systemImage: "arrow.right") }
            .disabled(position >= count)
        if let onMoveToCaret {
            Button(action: onMoveToCaret) { Label("Move to cursor", systemImage: "text.insert") }
        }
        Button(role: .destructive, action: onRemove) { Label("Remove", systemImage: "trash") }
    }

    private func toggle() {
        guard let url = playableURL else { return }
        playback.toggle(attachment.id, url: url)
    }
}

// MARK: - Drag

/// What a tile carries while it is dragged along the strip: only its id.
/// Its own content type, so the editor and the composer's media drop (which
/// take images and movies) never accept it, and dropping it anywhere but the
/// strip does nothing.
struct ComposeAttachmentDrag: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .composeAttachmentDrag)
    }
}

extension UTType {
    static let composeAttachmentDrag = UTType(exportedAs: "to.loge.nvault.compose-attachment")
}

/// The picture under the finger (or pointer) while a tile is dragged.
struct ComposeAttachmentDragPreview: View {
    let attachment: ComposeView.Attachment
    let side: CGFloat

    var body: some View {
        Group {
            if let thumbnail = attachment.thumbnail {
                Image(platformImage: thumbnail).resizable().scaledToFill()
            } else if let data = attachment.data, let img = PlatformImage(data: data) {
                Image(platformImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.platformSecondaryGroupedBackground
                    Image(systemName: attachment.isVideo ? "video.fill"
                          : attachment.type.conforms(to: .audio) ? "waveform" : "photo")
                        .font(.appTitle)
                        .foregroundColor(.accentText)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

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

// MARK: - Video surface

/// The bare picture of a player, no system controls: the tile's own play
/// button and progress line are the controls, and at tile size the system
/// ones would cover the whole frame.
#if os(iOS)
private struct TilePlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
#else
private struct TilePlayerLayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let layer = view.layer as? AVPlayerLayer, layer.player !== player { layer.player = player }
    }
}
#endif
