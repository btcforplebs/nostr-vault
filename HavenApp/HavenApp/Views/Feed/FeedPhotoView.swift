import SwiftUI

/// Renders a photo with proper caching and aspect ratio.
///
/// When not in thumbnail mode, the view sizes itself to the image's natural
/// aspect ratio so portrait photos fill the available width instead of being
/// letterboxed inside a square/landscape container. A separate portrait cap
/// keeps extreme aspect ratios from dominating the feed.
struct FeedPhotoView: View {
    let url: URL
    let isThumbnail: Bool
    var fillsFrame: Bool = false
    /// A thumbnail at the photo's own shape, whole, instead of a cropped square.
    var fits: Bool = false
    /// Light media (LightMediaRule): decoded at thumbnail size, not kept in
    /// the memory cache, so the full-size photo shows once it ends.
    var light: Bool = false
    var landscapeMaxHeight: CGFloat = 400
    var portraitMaxHeight: CGFloat = 600

    @State private var image: PlatformImage?
    @State private var aspectRatio: CGFloat?
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var phase: MeshMediaPhase = .loading
    @Environment(\.meshMediaNote) private var meshNote

    init(url: URL, isThumbnail: Bool, fillsFrame: Bool = false, fits: Bool = false, light: Bool = false,
         landscapeMaxHeight: CGFloat = 400, portraitMaxHeight: CGFloat = 600) {
        self.url = url
        self.isThumbnail = isThumbnail
        self.fillsFrame = fillsFrame
        self.fits = fits
        self.light = light
        self.landscapeMaxHeight = landscapeMaxHeight
        self.portraitMaxHeight = portraitMaxHeight
        // A photo already decoded (prefetched, or seen before) is drawn on the
        // first frame. Set later in onAppear it was an insertion, and the
        // image's fade-in showed the grey placeholder under every carousel
        // page swiped to.
        if let cached = MediaCacheService.shared.cachedImage(for: url) {
            _image = State(initialValue: cached)
            _aspectRatio = State(initialValue: Self.ratioFor(cached))
        }
    }

    var body: some View {
        ZStack {
            // Grey only behind a thumbnail, or while a photo is loading.
            if (isThumbnail && !fits) || image == nil {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.platformTertiaryGroupedBackground)
            }

            if let image = image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: (isThumbnail && !fits) || fillsFrame ? .fill : .fit)
                    .transition(.opacity.animation(Motion.media))
            } else if loadFailed {
                MediaFailedPlaceholder(url: url, compact: isThumbnail)
            } else {
                MediaLoadingPlaceholder(url: url, isLoading: isLoading && phase == .loading)
                    .transition(MediaLoadingPlaceholder.removal)
                MeshMediaStatusView(phase: phase)
            }
        }
        .aspectRatio(fits ? (displayAspectRatio ?? 1) : isThumbnail || fillsFrame ? nil : displayAspectRatio, contentMode: .fit)
        // A fitted thumbnail keeps the photo's height; .infinity would
        // stretch the box to the whole square again.
        .frame(maxHeight: fillsFrame ? .infinity : fits ? nil : heightCap)
        .clipped()
        // The box is the picture's own size, not the row's width, so a tap
        // beside a tall photo falls through to the post (see framePicture).
        .fitUnderCap(ratio: isThumbnail || fillsFrame ? nil : displayAspectRatio, cap: heightCap)
        .onAppear {
            MediaCacheService.shared.setDownloadPriority(.normal, for: url)
            loadImage()
        }
        .onDisappear {
            // Scrolled away before it loaded: let on-screen photos go first.
            if image == nil { MediaCacheService.shared.setDownloadPriority(.low, for: url) }
        }
    }

    /// The decoded image's ratio, or the note's `imeta` `dim` until it lands,
    /// so the row is already the right height when the pixels arrive.
    private var displayAspectRatio: CGFloat? {
        aspectRatio ?? Self.knownRatios[url] ?? MediaHints.shared.hint(for: url)?.aspectRatio
            ?? (loadFailed ? 16 / 9 : nil)
    }

    /// Ratios of photos already decoded this session. A row that scrolls off
    /// and back comes back as a new view; without this it opened at the
    /// placeholder height and snapped to the photo's shape again, moving
    /// everything below it.
    @MainActor private static var knownRatios: [URL: CGFloat] = [:]

    private var heightCap: CGFloat {
        if isThumbnail { return .infinity }
        guard let ratio = displayAspectRatio else { return landscapeMaxHeight }
        return ratio < 1 ? portraitMaxHeight : landscapeMaxHeight
    }

    private func loadImage() {
        guard image == nil, !isLoading else { return }
        loadFailed = false

        // Fast path: check in-memory decoded image cache (no disk I/O)
        // A photo read by the note's own imeta hash is cached under that hash.
        let imetaSha256 = meshNote?.imetaSha256[url.absoluteString]
        let blobKey = imetaSha256.map { MeshMediaRouter.blobCacheKey(sha256: $0) }
        if let cached = MediaCacheService.shared.cachedImage(for: url)
            ?? blobKey.flatMap({ MediaCacheService.shared.cachedImage(for: $0) }) {
            self.image = cached
            self.aspectRatio = ratioFor(cached); Self.knownRatios[url] = self.aspectRatio
            return
        }

        isLoading = true
        phase = .loading

        Task {
            if let (data, cacheKey) = await MediaCacheService.shared.fetchData(
                url: url, meshAuthor: meshNote?.author, imetaSha256: imetaSha256,
                onLookup: { phase = .meshLookup }
            ) {
                let maxDimension = CGFloat(LightMediaRule.photoMaxDimension(isThumbnail: isThumbnail, light: light))
                if let downsampled = await ImageDownsampler.downsample(data: data, maxDimension: maxDimension) {
                    if !light || isThumbnail { MediaCacheService.shared.cacheImage(downsampled, for: cacheKey) }
                    await MainActor.run {
                        // No `withAnimation`: the row must take its final
                        // height in one frame. Animating `aspectRatio` grew
                        // the row over 0.18s and slid every post below it
                        // mid-scroll. The image's own `.transition` still
                        // fades the pixels in.
                        self.image = downsampled
                        self.aspectRatio = ratioFor(downsampled); Self.knownRatios[url] = self.aspectRatio
                        self.isLoading = false
                    }
                } else if let img = PlatformImage(data: data) {
                    MediaCacheService.shared.cacheImage(img, for: cacheKey)
                    await MainActor.run {
                        self.image = img
                        self.aspectRatio = ratioFor(img); Self.knownRatios[url] = self.aspectRatio
                        self.isLoading = false
                    }
                } else {
                    await MainActor.run { self.isLoading = false; self.phase = .notFound; self.loadFailed = true }
                }
            } else {
                // A failed photo draws MediaFailedPlaceholder, which says
                // "Couldn't reach the owner's vault" only for a `.fips` link,
                // even after a failed mesh try for an https one (3.0.1 #8).
                await MainActor.run {
                    self.isLoading = false
                    self.phase = .failed(after: phase, meshOnly: MediaCacheService.isMeshOnly(url))
                    self.loadFailed = true
                }
            }
        }
    }

    private func ratioFor(_ img: PlatformImage) -> CGFloat? { Self.ratioFor(img) }

    private static func ratioFor(_ img: PlatformImage) -> CGFloat? {
        let size = img.size
        guard size.width > 0, size.height > 0 else { return nil }
        return size.width / size.height
    }
}
