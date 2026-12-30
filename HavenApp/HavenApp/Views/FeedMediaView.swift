import SwiftUI
import AVFoundation
import ImageIO

// MARK: - Media Type Classification

/// Classifies a URL into a media type for rendering decisions.
enum FeedMediaType {
    case photo
    case gif
    case video
    case audio
    case unknown

    /// Fast classification from file extension alone — no network needed.
    static func fromExtension(_ url: URL) -> FeedMediaType? {
        let ext = url.pathExtension.lowercased()
        if ext == "gif" { return .gif }
        if SupportedMediaFormats.imageExtensions.contains(ext) { return .photo }
        if SupportedMediaFormats.videoExtensions.contains(ext) { return .video }
        if SupportedMediaFormats.audioExtensions.contains(ext) { return .audio }
        return ext.isEmpty ? nil : nil // Unknown extension — need HEAD
    }

    /// Classification from a MIME content-type string.
    static func fromContentType(_ contentType: String) -> FeedMediaType {
        FeedMediaType(MediaKindResolver.kind(fromMime: contentType))
    }

    init(_ kind: MediaKind) {
        switch kind {
        case .video: self = .video
        case .gif: self = .gif
        case .image: self = .photo
        case .audio: self = .audio
        case .unknown: self = .unknown
        }
    }
}

// MARK: - FeedMediaView

/// Unified media rendering component for the feed.
/// Replaces `FeedMediaThumbnail` with proper inline rendering for each media type:
/// - **Photos**: Cached image with aspect ratio preservation and fade-in
/// - **GIFs**: AnimatedImage (native UIImageView/NSImageView) with auto-play
/// - **Videos**: Inline muted autoplay with looping
/// - **Audio**: A play card on the app-wide player
struct FeedMediaView: View {
    let url: URL
    /// When true, tapping opens the full-screen media viewer.
    var onTap: (() -> Void)? = nil
    /// Maximum height for landscape/square media. Portraits use `portraitMaxHeight`
    /// so they can grow tall enough to fill the available width instead of being
    /// letterboxed inside a landscape container.
    var maxHeight: CGFloat = 400
    /// Maximum height for portrait media. Generous so tall photos/GIFs fill the
    /// full width instead of leaving empty bars on the sides.
    var portraitMaxHeight: CGFloat = 600
    /// Whether this is displayed as a thumbnail in a grid (use square aspect ratio).
    var isThumbnail: Bool = false
    /// Plays a GIF thumbnail instead of showing its first frame. For a single
    /// thumbnail beside a line of text; grids stay still.
    var animatesThumbnail: Bool = false
    /// Fills the frame it is given edge to edge, cropping if it must (a
    /// carousel page), instead of fitting with empty space around it.
    var fillsFrame: Bool = false
    /// A thumbnail that shows the whole picture at its own shape, fitted in
    /// the box its caller gives it, instead of a cropped square (condensed
    /// and threaded feed lines, Logen 11-01).
    var thumbnailFits: Bool = false

    var body: some View {
        // A row that switches link on screen starts over, and the old picture goes at
        // once, even mid-animation. The stack keeps the callers' own fades working.
        ZStack {
            FeedMediaContent(
                url: url, onTap: onTap, maxHeight: maxHeight, portraitMaxHeight: portraitMaxHeight, isThumbnail: isThumbnail,
                animatesThumbnail: animatesThumbnail, fillsFrame: fillsFrame, thumbnailFits: thumbnailFits
            )
            .id(url).transition(.identity)
        }
    }
}

/// One link's media, for as long as its row shows that link.
private struct FeedMediaContent: View {
    let url: URL
    let onTap: (() -> Void)?
    let maxHeight: CGFloat
    let portraitMaxHeight: CGFloat
    let isThumbnail: Bool
    let animatesThumbnail: Bool
    let fillsFrame: Bool
    let thumbnailFits: Bool

    @ObservedObject private var lightMedia = LightMediaMode.shared
    @Environment(\.mediaZoomNamespace) private var zoomNamespace
    @Environment(\.meshMediaNote) private var meshNote
    @Environment(\.heldMediaShapes) private var heldShapes
    @State private var mediaType: FeedMediaType?
    @State private var isDetecting: Bool = false
    @State private var videoAspectRatio: CGFloat?
    /// The still was tapped: the clip loads and plays.
    @State private var videoPlayRequested = false
    /// This picture's own promise not to change shape while it is on screen.
    @State private var ownShapes = HeldMediaShapes()
    /// A carousel has a fixed height, so its pages keep finding their shape.
    @Environment(\.videoCanPage) private var isCarouselPage
    /// The drawn picture's shape when it isn't the box's: only it takes taps.
    @State private var pictureRatio: CGFloat?
    /// The placeholder came first; what follows keeps the placeholder's box.
    private var waitedForType: Bool { holdsBox && (ownShapes.waitedForType(of: url) || heldShapes?.waitedForType(of: url) == true) }

    var body: some View {
        Group {
            // Known already (its extension, or its line's thumbnail found
            // out): the real view on the first frame, not a grey box.
            if let type = mediaType ?? MediaKindResolver.cachedKind(for: url).map(FeedMediaType.init) {
                resolvedMediaView(type)
            } else {
                // Still detecting — show shimmer placeholder
                placeholderView
                    .onAppear { detectMediaType() }
            }
        }
    }

    // MARK: - Resolved Views

    @ViewBuilder
    private func resolvedMediaView(_ type: FeedMediaType) -> some View {
        switch type {
        case .gif:
            // In Low data a GIF is its first frame, through the engine like
            // a photo (small copy, or a tap over 5 MB), never the whole file.
            if lightMedia.lowData { photoView } else { gifView }
        case .video:
            videoView
        case .audio:
            // Plays in place; there is nothing for the media viewer to show.
            if waitedForType, let ratio = boxRatio {
                // It waited in a picture's box, and keeps that height until
                // the row is drawn again.
                Color.clear
                    .fitUnderCap(ratio: ratio, cap: pictureCap(ratio))
                    .frame(maxWidth: .infinity)
                    .overlay(FeedAudioCard(url: url))
            } else {
                FeedAudioCard(url: url, isThumbnail: isThumbnail)
            }
        case .photo, .unknown:
            photoView
        }
    }

    private var gifView: some View {
        FeedGIFView(
            url: url,
            isThumbnail: isThumbnail,
            animatesThumbnail: animatesThumbnail,
            fits: fitsThumbnail,
            light: lightMedia.isOn,
            landscapeMaxHeight: maxHeight,
            portraitMaxHeight: portraitMaxHeight,
            boxRatio: boxRatio,
            onShape: pictureDrawn,
            keepsGrey: !holdsBox
        )
        .pictureFrame(self)
    }

    private var videoView: some View {
        Group {
            if isThumbnail || (!videoPlayRequested && videoPlan != .preload) {
                // A still: thumbnails always, and a clip that waits for a tap
                // (over 10 MB, size unknown, or Low data). It is read by byte
                // range, or in Low data is the poster or a frame already here
                // (MediaPolicy.videoPlan); the clip itself is read only after a tap.
                FeedVideoThumbnailView(
                    url: url,
                    showPlayOverlay: !isThumbnail,
                    avoidFullDownload: true,
                    still: LightMediaRule.videoStill(light: videoPlan == .stillOnly, hasPoster: poster != nil),
                    poster: poster,
                    fills: isThumbnail && !fitsThumbnail,
                    onAspectRatio: videoShapeFound
                )
                .aspectRatio(thumbnailRatio, contentMode: isThumbnail && !fitsThumbnail ? .fill : .fit)
                .onTapGestureIfSome(isThumbnail ? openViewer : { videoPlayRequested = true })
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(isThumbnail ? "Video" : "Play video")
            } else {
                // Loaded ahead (up to 10 MB) or tapped: the player, paused on
                // its first frame until a tap. Its own body tap plays it, then
                // opens the viewer (onTap). A container tap here was high
                // priority and took the taps meant for its mute and PiP
                // buttons, opening the viewer instead (PiP plan lane B).
                InlineFeedVideoPlayer(
                    url: url,
                    poster: poster,
                    startsPlaying: videoPlayRequested,
                    playsOnTap: true,
                    onTap: openViewer,
                    onAspectRatio: videoShapeFound
                )
                .aspectRatio(thumbnailRatio, contentMode: isThumbnail && !fitsThumbnail ? .fill : .fit)
            }
        }
        // A portrait narrows to stay under the cap whole instead of being cut.
        .frame(maxWidth: fitsThumbnail ? nil : isThumbnail ? .infinity : FeedVideoShape.maxWidth(ratio: videoShapeRatio, heightCap: videoHeightCap))
        .frame(maxWidth: fitsThumbnail ? nil : .infinity)
        .frame(maxHeight: fitsThumbnail ? nil : isThumbnail ? .infinity : videoHeightCap)
        .mediaFrame(isThumbnail: isThumbnail)
        .mediaZoomSource(url, namespace: onTap == nil ? nil : zoomNamespace)
    }

    /// The note's imeta poster for this video, if it published one.
    private var poster: URL? {
        meshNote?.videoPosters[url.absoluteString].flatMap(URL.init(string:))
            ?? MediaHints.shared.hint(for: url)?.image
    }

    /// Load ahead (up to 10 MB), a still until a tap, or in Low data (and
    /// light media) the still only. Size from the note's imeta `size`.
    private var videoPlan: MediaPolicy.VideoPlan {
        MediaPolicy.videoPlan(bytes: MediaHints.shared.hint(for: url)?.bytes, lowData: lightMedia.isOn)
    }

    /// In a post, the box's shape. For a thumbnail, the video's own once a
    /// frame or the player says so; the note's `imeta` `dim` only until then,
    /// since some clients publish a portrait phone video's stored (landscape)
    /// size there.
    private var videoShapeRatio: CGFloat? {
        boxRatio ?? videoAspectRatio ?? MediaShapes.shared[url] ?? hintAspectRatio
    }

    private func videoShapeFound(_ ratio: CGFloat) {
        guard ratio > 0 else { return }
        videoAspectRatio = ratio
        MediaShapes.shared[url] = ratio
    }

    /// Fitting the whole picture only means anything for a thumbnail.
    private var fitsThumbnail: Bool { isThumbnail && thumbnailFits }

    /// A cropped thumbnail is square; a fitted one takes the video's shape
    /// (square until that is known).
    private var thumbnailRatio: CGFloat? {
        guard isThumbnail else { return videoShapeRatio }
        return thumbnailFits ? (videoShapeRatio ?? 1) : 1
    }

    /// Height cap for inline video: portraits get the taller cap (see
    /// `FeedVideoShape`); the landscape cap until the shape is known.
    private var videoHeightCap: CGFloat {
        // The placeholder's cap, which is taller than a video's.
        if waitedForType, let boxRatio { return pictureCap(boxRatio) }
        return FeedVideoShape.heightCap(ratio: videoShapeRatio, landscapeCap: maxHeight, portraitCap: portraitMaxHeight)
    }

    private var photoView: some View {
        FeedPhotoView(
            url: url,
            isThumbnail: isThumbnail,
            fillsFrame: fillsFrame,
            fits: fitsThumbnail,
            light: lightMedia.isOn,
            landscapeMaxHeight: maxHeight,
            portraitMaxHeight: portraitMaxHeight,
            boxRatio: boxRatio,
            onShape: pictureDrawn
        )
        .pictureFrame(self)
    }

    /// Frames a photo or GIF and gives it its tap. In a post the tap and the
    /// zoom source sit on the picture itself, not on the full-width box: the
    /// empty space beside a tall photo is the post, and a tap there opens the
    /// thread like the text does (Logen 12-08). Thumbnails keep their tile.
    @ViewBuilder
    fileprivate func framePicture<V: View>(_ picture: V) -> some View {
        if isThumbnail {
            picture
                .frame(maxWidth: fitsThumbnail ? nil : .infinity)
                .mediaFrame(isThumbnail: true)
                .onTapGestureIfSome(openViewer)
                .mediaZoomSource(url, namespace: onTap == nil ? nil : zoomNamespace)
        } else {
            picture
                .mediaFrame(isThumbnail: false, pictureRatio: pictureRatio)
                .onTapGestureIfSome(openViewer)
                .mediaZoomSource(url, namespace: onTap == nil ? nil : zoomNamespace)
                .frame(maxWidth: .infinity)
        }
    }

    /// The tap, telling the viewer which note the photo is from.
    private var openViewer: (() -> Void)? {
        onTap.map { tap in { MeshMediaTap.opened(meshNote); tap() } }
    }

    /// Aspect ratio the note published in its `imeta` `dim`, if any.
    private var hintAspectRatio: CGFloat? {
        MediaHints.shared.hint(for: url)?.aspectRatio
    }

    /// The box a post's picture keeps while on screen, whatever its state: the shape
    /// known when the row was drawn, or 4:3. nil for a thumbnail or carousel page.
    private var boxRatio: CGFloat? {
        if isThumbnail { return nil }
        if !holdsBox { return heldShapes?.ratio(for: url, known: knownRatio) }
        return ownShapes.ratio(for: url, known: heldShapes?.ratio(for: url, known: knownRatio) ?? knownRatio)
    }

    /// One picture in a post, as opposed to a thumbnail or carousel page.
    private var holdsBox: Bool { !isThumbnail && !fillsFrame && !isCarouselPage }

    /// What is known before anything loads: a copy already in memory, the
    /// shape it had last time, or what the note published.
    private var knownRatio: CGFloat? {
        FeedPhotoView.decodedRatio(url: url, light: lightMedia.isOn)
            ?? MediaCacheService.shared.memoryThumbnail(for: url).flatMap { FeedVideoShape.ratio(of: $0.size) }
            ?? MediaShapes.shared[url] ?? hintAspectRatio
    }

    private func pictureCap(_ ratio: CGFloat) -> CGFloat { ratio < 1 ? portraitMaxHeight : maxHeight }

    private func pictureDrawn(_ ratio: CGFloat) {
        guard holdsBox, let boxRatio, abs(ratio / boxRatio - 1) > 0.01 else { return }
        pictureRatio = ratio
    }

    @ViewBuilder
    private var placeholderView: some View {
        if !isThumbnail, let ratio = (holdsBox ? boxRatio : nil) ?? MediaShapes.shared[url] ?? hintAspectRatio {
            // The box the media itself will be drawn in.
            placeholderShape
                .fitUnderCap(ratio: ratio, cap: pictureCap(ratio))
                .frame(maxWidth: .infinity)
        } else {
            placeholderShape
                .frame(maxWidth: .infinity)
                .frame(height: isThumbnail ? nil : 200)
                .aspectRatio(isThumbnail ? 1 : nil, contentMode: .fill)
        }
    }

    private var placeholderShape: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.platformTertiaryGroupedBackground)
            .overlay(MediaLoadingPlaceholder(url: url, isLoading: true))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.platformSeparator, lineWidth: 0.5)
            )
    }

    // MARK: - Type Detection

    private func detectMediaType() {
        if holdsBox { [ownShapes, heldShapes].forEach { $0?.waitForType(of: url) } }
        // Fast path: extension / MIME hint / detector cache — no network.
        if let kind = MediaKindResolver.cachedKind(for: url) {
            self.mediaType = FeedMediaType(kind)
            return
        }

        // Slow path: HTTP HEAD request (+ magic-byte sniff for octet-stream servers)
        guard !isDetecting else { return }
        isDetecting = true
        Task { @MainActor in
            let kind = await MediaKindResolver.kind(for: url)
            // Unknown resolves to photo — the historical fallback.
            self.mediaType = kind == .unknown ? .photo : FeedMediaType(kind)
            self.isDetecting = false
        }
    }
}

// MARK: - FeedGIFView (cached, aspect-preserving)

/// Renders a GIF with proper caching, auto-play, and aspect ratio.
private struct FeedGIFView: View {
    let url: URL
    let isThumbnail: Bool
    var animatesThumbnail: Bool = false
    /// A thumbnail at the GIF's own shape, whole, instead of a cropped square.
    var fits: Bool = false
    /// Light media (LightMediaRule): a still, no animation.
    var light: Bool = false
    var landscapeMaxHeight: CGFloat = 400
    var portraitMaxHeight: CGFloat = 600
    /// The shape of the box in a post; nil for a thumbnail or carousel page.
    var boxRatio: CGFloat?
    /// Says the GIF's own shape once it is drawn.
    var onShape: ((CGFloat) -> Void)?
    /// A thumbnail or carousel page, which the GIF may not fill.
    var keepsGrey = false

    @State private var aspectRatio: CGFloat?
    @State private var isLoading = true
    @State private var phase: MeshMediaPhase = .loading

    var body: some View {
        ZStack {
            // A picture in a post has it only while loading.
            if keepsGrey || isLoading {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.platformTertiaryGroupedBackground)
                    .transition(MediaLoadingPlaceholder.removal)
            }

            AnimatedImage(
                url: url,
                contentMode: isThumbnail && !fits ? .fill : .fit,
                shouldAnimate: LightMediaRule.animatesGIF(isThumbnail: isThumbnail, animatesThumbnail: animatesThumbnail, light: light),
                targetSize: isThumbnail && animatesThumbnail ? CGSize(width: 80, height: 80) : nil,
                onLoad: { size in
                    // As in FeedPhotoView: the box stays, only the opacity
                    // below is animated.
                    if size.width > 0 && size.height > 0 {
                        self.aspectRatio = size.width / size.height
                        MediaShapes.shared[url] = size.width / size.height
                        onShape?(size.width / size.height)
                    }
                    self.isLoading = false
                    self.phase = .loading
                },
                onPhase: { phase = $0 }
            )
            .animation(Motion.media) { $0.opacity(isLoading ? 0 : 1) }

            if isLoading {
                // A frame already here, so a GIF opening from its line has no grey box.
                if !isThumbnail, let still = MediaCacheService.shared.cachedImage(for: url) {
                    Image(platformImage: still).resizable().aspectRatio(contentMode: .fit)
                } else {
                    MediaLoadingPlaceholder(url: url, isLoading: phase == .loading)
                        .transition(MediaLoadingPlaceholder.removal)
                }
                MeshMediaStatusView(phase: phase)
            }
        }
        // A thumbnail fills the square its caller gives it. A nil ratio would
        // fit the image's own shape and letterbox a wide GIF inside the square.
        .aspectRatio(isThumbnail ? (fits ? (displayAspectRatio ?? 1) : 1) : displayAspectRatio,
                     contentMode: isThumbnail && !fits ? .fill : .fit)
        .frame(maxHeight: fits ? nil : heightCap)
        .fitUnderCap(ratio: isThumbnail ? nil : displayAspectRatio, cap: heightCap)
    }

    private var displayAspectRatio: CGFloat? {
        boxRatio ?? aspectRatio ?? MediaShapes.shared[url] ?? MediaHints.shared.hint(for: url)?.aspectRatio
    }

    private var heightCap: CGFloat {
        if isThumbnail { return .infinity }
        guard let ratio = displayAspectRatio else { return landscapeMaxHeight }
        return ratio < 1 ? portraitMaxHeight : landscapeMaxHeight
    }
}

// MARK: - View Extension

extension View {
    @ViewBuilder
    func onTapGestureIfSome(_ action: (() -> Void)?) -> some View {
        if let action = action {
            self.highPriorityGesture(TapGesture().onEnded { action() })
        } else {
            self
        }
    }
}

// MARK: - Failed placeholder

/// What a photo shows when it could not be loaded. A vault link (`.fips`)
/// names the owner's vault, so it says that vault wasn't reached; any other
/// link is a plain broken image — its server is not the owner's vault, and
/// saying so would send them looking in the wrong place.
struct MediaFailedPlaceholder: View {
    let url: URL
    var compact = false

    var body: some View {
        let vault = MediaVaultLink.isVault(url)
        // A `blossom:` link names no server of its own: none of the ones
        // tried had it, which the line says plainly.
        let blossom = BlossomURI.isURI(url) || HtreeLink.isURI(url)
        VStack(spacing: 6) {
            Image(systemName: vault ? "externaldrive.badge.xmark" : "photo.badge.exclamationmark")
                .font(.appSystem(size: compact ? 18 : 26))
            if vault && !compact {
                Text(MediaVaultLink.unreachedText)
                    .font(.appSystem(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
            } else if blossom && !compact {
                Text("Media unavailable")
                    .font(.appSystem(size: 13, weight: .medium))
            }
        }
        .foregroundColor(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: compact ? nil : 120)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vault ? MediaVaultLink.unreachedText : blossom ? "Media unavailable" : "Image unavailable")
    }
}

// MARK: - Loading placeholder

/// What a photo shows before its pixels arrive. With a NIP-92 `blurhash` it is
/// a blurred preview of the image; without one it is the plain card fill, and
/// a spinner appears only if the load is still going after 0.6s, so an image
/// that lands quickly never flashes a spinner first.
struct MediaLoadingPlaceholder: View {
    let url: URL
    let isLoading: Bool

    @State private var spinnerDue = false

    /// Stay under the arriving image until its fade has finished; dropping the
    /// preview at once would flash the empty card between the two.
    static var removal: AnyTransition {
        .asymmetric(insertion: .identity, removal: .opacity.animation(Motion.media.delay(0.18)))
    }

    var body: some View {
        if let preview = BlurHashDecoder.image(for: MediaHints.shared.hint(for: url)?.blurhash) {
            Image(decorative: preview, scale: 1)
                .resizable()
                .interpolation(.medium)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
        } else if isLoading {
            ZStack {
                if spinnerDue {
                    ProgressView()
                        .tint(Color.havenPurple.opacity(0.6))
                        .transition(.opacity.animation(Motion.fade))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                try? await Task.sleep(for: .milliseconds(600))
                spinnerDue = true
            }
        }
    }
}

// MARK: - BlurHash

/// Decodes a BlurHash (https://blurha.sh) into a small CGImage that SwiftUI
/// scales up. Kept in this file rather than its own so the change does not
/// regenerate the Xcode project under two other open feed PRs.
enum BlurHashDecoder {
    /// Output is always 32x32: a blurhash has at most 9x9 components, so more
    /// pixels add nothing once it is stretched to the card.
    private static let side = 32

    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 500
        return cache
    }()

    static func image(for hash: String?) -> CGImage? {
        guard let hash, !hash.isEmpty else { return nil }
        if let cached = cache.object(forKey: hash as NSString) { return cached }
        guard let image = decode(hash) else { return nil }
        cache.setObject(image, forKey: hash as NSString)
        return image
    }

    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~")
    private static let digit: [Character: Int] = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })

    private static func decode83(_ s: Substring) -> Int? {
        var value = 0
        for ch in s {
            guard let d = digit[ch] else { return nil }
            value = value * 83 + d
        }
        return value
    }

    private static func sRGBToLinear(_ v: Int) -> Float {
        let x = Float(v) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    private static func linearToSRGB(_ v: Float) -> UInt8 {
        let x = max(0, min(1, v))
        let s = x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, (s * 255 + 0.5).rounded(.down))))
    }

    private static func signPow(_ v: Float, _ e: Float) -> Float {
        copysign(pow(abs(v), e), v)
    }

    static func decode(_ hash: String) -> CGImage? {
        let chars = Array(hash)
        guard chars.count >= 6, let sizeFlag = decode83(Substring(String(chars[0]))) else { return nil }
        let nx = sizeFlag % 9 + 1
        let ny = sizeFlag / 9 + 1
        guard chars.count == 4 + 2 * nx * ny,
              let quantMax = decode83(Substring(String(chars[1]))) else { return nil }
        let maxAC = Float(quantMax + 1) / 166

        func sub(_ from: Int, _ len: Int) -> Substring { Substring(String(chars[from..<(from + len)])) }

        var colors: [(Float, Float, Float)] = []
        colors.reserveCapacity(nx * ny)
        guard let dc = decode83(sub(2, 4)) else { return nil }
        colors.append((sRGBToLinear(dc >> 16), sRGBToLinear((dc >> 8) & 255), sRGBToLinear(dc & 255)))
        for i in 1..<(nx * ny) {
            guard let ac = decode83(sub(4 + i * 2, 2)) else { return nil }
            let r = ac / (19 * 19), g = (ac / 19) % 19, b = ac % 19
            colors.append((
                signPow((Float(r) - 9) / 9, 2) * maxAC,
                signPow((Float(g) - 9) / 9, 2) * maxAC,
                signPow((Float(b) - 9) / 9, 2) * maxAC
            ))
        }

        let n = side
        var pixels = [UInt8](repeating: 255, count: n * n * 4)
        // Basis cosines are separable: precompute each axis once.
        let cosX = (0..<nx).map { i in (0..<n).map { x in cos(Float.pi * Float(x * i) / Float(n)) } }
        let cosY = (0..<ny).map { j in (0..<n).map { y in cos(Float.pi * Float(y * j) / Float(n)) } }
        for y in 0..<n {
            for x in 0..<n {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for j in 0..<ny {
                    let cy = cosY[j][y]
                    for i in 0..<nx {
                        let basis = cosX[i][x] * cy
                        let c = colors[i + j * nx]
                        r += c.0 * basis; g += c.1 * basis; b += c.2 * basis
                    }
                }
                let o = (y * n + x) * 4
                pixels[o] = linearToSRGB(r)
                pixels[o + 1] = linearToSRGB(g)
                pixels[o + 2] = linearToSRGB(b)
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

// MARK: - FeedAudioCard

/// An audio file shared in a post (an MP3 link, or a Blossom blob that turns
/// out to be audio): a play button on the app-wide player, so it keeps going
/// in the mini player and on the lock screen like a Wavlake song.
struct FeedAudioCard: View {
    let url: URL
    /// A grid or one-line thumbnail: just the audio glyph, no controls.
    var isThumbnail: Bool = false
    @ObservedObject private var player = MusicPlayerService.shared

    private var title: String {
        let name = url.deletingPathExtension().lastPathComponent.removingPercentEncoding
            ?? url.deletingPathExtension().lastPathComponent
        // A Blossom hash, or no file name at all, says nothing to a person.
        let isHash = name.count == 64 && name.allSatisfy(\.isHexDigit)
        return name.isEmpty || name == "/" || isHash ? "Audio" : name
    }

    private var track: PlayerTrack {
        PlayerTrack(id: url.absoluteString, title: title, artist: url.host ?? "",
                    artworkURL: nil, audioURL: url, duration: nil)
    }

    var body: some View {
        if isThumbnail {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.platformTertiaryGroupedBackground)
                .overlay(Image(systemName: "waveform").font(.appSystem(size: 22)).foregroundColor(.secondary))
                .accessibilityLabel("Audio")
        } else {
            card
        }
    }

    private var card: some View {
        let isCurrent = player.current?.id == url.absoluteString
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.havenPurple.opacity(0.15))
                .frame(width: 52, height: 52)
                .overlay(Image(systemName: "waveform").font(.appSystem(size: 22)).foregroundColor(.accentText))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.appSystem(size: 15, weight: .semibold)).lineLimit(1)
                if let host = url.host {
                    Text(host).font(.appSystem(size: 13)).foregroundColor(.secondary).lineLimit(1)
                }
                Label(url.pathExtension.isEmpty ? "Audio" : url.pathExtension.uppercased(), systemImage: "music.note")
                    .font(.appSystem(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                if isCurrent { player.togglePlayPause() } else { player.play(tracks: [track]) }
            } label: {
                Image(systemName: isCurrent && player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.appSystem(size: 38))
                    .foregroundColor(.accentText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCurrent && player.isPlaying ? "Pause \(title)" : "Play \(title)")
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))
    }
}

private extension View {
    func pictureFrame(_ media: FeedMediaContent) -> some View {
        media.framePicture(self)
    }

    /// Full-size media in a post runs square to its edges, with no rounded
    /// frame, border or grey box (Logen: screen room). Grid and one-line
    /// thumbnails keep their rounded tile.
    @ViewBuilder
    func mediaFrame(isThumbnail: Bool, pictureRatio: CGFloat? = nil) -> some View {
        if isThumbnail {
            self.clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.platformSeparator, lineWidth: 0.5))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        } else {
            self.clipped().contentShape(FittedPictureShape(ratio: pictureRatio))
        }
    }
}

// MARK: - Mesh status

/// The web's FIPS box: a spinner and "Loading image over FIPS…" while the
/// author's vault is asked, a line of text when nothing came back. Drawn over
/// whatever placeholder the photo already shows. A tile too small for the
/// words keeps the spinner or icon and says them to VoiceOver.
struct MeshMediaStatusView: View {
    let phase: MeshMediaPhase
    var video: Bool = false
    /// On a dark backdrop (the full-screen viewer).
    var onDark: Bool = false

    var body: some View {
        if let text = phase.text(video: video) {
            GeometryReader { geo in
                let roomy = geo.size.width >= 120 && geo.size.height >= 70
                VStack(spacing: 6) {
                    if phase == .meshLookup {
                        ProgressView()
                            .controlSize(roomy ? .regular : .small)
                            .tint(onDark ? .white : Color.havenPurple.opacity(0.7))
                    } else if !roomy {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.appSystem(size: 14))
                    }
                    if roomy {
                        Text(text)
                            .font(.appSystem(size: 13, weight: .medium))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                }
                .foregroundStyle(onDark ? Color.white.opacity(0.8) : Color.secondary)
                .padding(.horizontal, roomy ? 14 : 6)
                .padding(.vertical, roomy ? 10 : 6)
                // Readable over a blurhash preview as over plain grey.
                .background(onDark ? AnyShapeStyle(.clear) : AnyShapeStyle(.ultraThinMaterial),
                            in: RoundedRectangle(cornerRadius: 10))
                .padding(8)
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(phase == .meshLookup ? .updatesFrequently : [])
            .transition(.opacity.animation(Motion.fade))
        }
    }
}
