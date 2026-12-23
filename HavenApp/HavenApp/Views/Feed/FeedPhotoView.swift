import SwiftUI

/// Renders a photo with proper caching and aspect ratio.
///
/// In a post the photo is fitted in the box its caller holds (`boxRatio`),
/// loading, failed or drawn, so the row never changes height. A separate
/// portrait cap keeps extreme aspect ratios from dominating the feed.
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
    /// The shape of the box in a post; nil for a thumbnail or carousel page.
    var boxRatio: CGFloat?
    /// Says the photo's own shape once it is drawn.
    var onShape: ((CGFloat) -> Void)?

    @State private var image: PlatformImage?
    @State private var aspectRatio: CGFloat?
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var phase: MeshMediaPhase = .loading
    /// Low data, over 5 MB: waits for a tap (the size when known).
    @State private var waitsForTap: Int64?? = nil
    @State private var tapped = false
    @State private var attempt = 0
    /// The small copy its line's thumbnail drew, under the photo until that
    /// has landed: a post opening from a line never flashes a grey box.
    private let standIn: PlatformImage?
    @Environment(\.meshMediaNote) private var meshNote

    init(url: URL, isThumbnail: Bool, fillsFrame: Bool = false, fits: Bool = false, light: Bool = false,
         landscapeMaxHeight: CGFloat = 400, portraitMaxHeight: CGFloat = 600,
         boxRatio: CGFloat? = nil, onShape: ((CGFloat) -> Void)? = nil) {
        self.url = url
        self.isThumbnail = isThumbnail
        self.fillsFrame = fillsFrame
        self.fits = fits
        self.light = light
        self.landscapeMaxHeight = landscapeMaxHeight
        self.portraitMaxHeight = portraitMaxHeight
        self.boxRatio = boxRatio
        self.onShape = onShape
        // A photo already decoded (prefetched, or seen before) is drawn on the
        // first frame. Set later in onAppear it was an insertion, and the
        // image's fade-in showed the grey placeholder under every carousel
        // page swiped to.
        let request = Self.request(url: url, isThumbnail: isThumbnail, light: light, tapped: false)
        if let cached = MediaCacheService.shared.cachedImage(for: url)
            ?? MediaEngine.shared.memoryImage(request, lowData: LightMediaMode.shared.lowData) {
            _image = State(initialValue: cached)
            _aspectRatio = State(initialValue: Self.ratioFor(cached))
            standIn = nil
        } else if !isThumbnail {
            let small = Self.request(url: url, isThumbnail: true, light: light, tapped: false)
            standIn = MediaEngine.shared.memoryImage(small, lowData: LightMediaMode.shared.lowData)
        } else {
            standIn = nil
        }
    }

    var body: some View {
        ZStack {
            // Grey only behind a thumbnail, or while a photo is loading.
            if (isThumbnail && !fits) || image == nil {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.platformTertiaryGroupedBackground)
            }

            if let standIn, image == nil {
                Image(platformImage: standIn)
                    .resizable()
                    .aspectRatio(contentMode: fillsFrame ? .fill : .fit)
                    .transition(MediaLoadingPlaceholder.removal)
            }

            if let image = image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: (isThumbnail && !fits) || fillsFrame ? .fill : .fit)
                    .transition(.opacity.animation(Motion.media))
            } else if let bytes = waitsForTap {
                MediaTapToLoad(bytes: bytes, compact: isThumbnail) {
                    tapped = true
                    waitsForTap = nil
                    attempt += 1
                }
            } else if loadFailed {
                MediaFailedPlaceholder(url: url, compact: isThumbnail)
            } else {
                if standIn == nil {
                    MediaLoadingPlaceholder(url: url, isLoading: isLoading && phase == .loading)
                        .transition(MediaLoadingPlaceholder.removal)
                }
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
        // Runs while the photo is on screen. Scrolling away cancels it, and
        // the download with it unless another view still wants the file.
        .task(id: attempt) { await loadImage() }
    }

    /// In a post, the box's shape, whatever the photo turns out to be. For a
    /// thumbnail, the decoded image's ratio, or the note's `imeta` `dim`
    /// until it lands.
    private var displayAspectRatio: CGFloat? {
        if let boxRatio { return boxRatio }
        let known = aspectRatio ?? standIn.flatMap(Self.ratioFor) ?? MediaShapes.shared[url]
            ?? MediaHints.shared.hint(for: url)?.aspectRatio
        return known ?? (loadFailed ? 16 / 9 : nil)
    }

    private var heightCap: CGFloat {
        if isThumbnail { return .infinity }
        guard let ratio = displayAspectRatio else { return landscapeMaxHeight }
        return ratio < 1 ? portraitMaxHeight : landscapeMaxHeight
    }

    /// The shape of a copy already decoded (prefetched, or its line's
    /// thumbnail), which this view draws on its first frame.
    static func decodedRatio(url: URL, light: Bool) -> CGFloat? {
        let lowData = LightMediaMode.shared.lowData
        let image = MediaCacheService.shared.cachedImage(for: url)
            ?? MediaEngine.shared.memoryImage(request(url: url, isThumbnail: false, light: light, tapped: false), lowData: lowData)
            ?? MediaEngine.shared.memoryImage(request(url: url, isThumbnail: true, light: light, tapped: false), lowData: lowData)
        return image.flatMap(ratioFor)
    }

    /// What the engine is asked for: a feed photo at 800 pt (300 in light
    /// media), a thumbnail as a grid tile.
    private static func request(url: URL, isThumbnail: Bool, light: Bool, tapped: Bool) -> MediaEngine.Request {
        MediaEngine.Request(url: url, purpose: isThumbnail ? .grid : .feed,
                            points: LightMediaRule.photoMaxDimension(isThumbnail: isThumbnail, light: light),
                            tapped: tapped)
    }

    private func show(_ loaded: PlatformImage) {
        // The box stays as it is (`boxRatio`); the photo is fitted in it and
        // its own `.transition` fades the pixels in. Its shape is kept for
        // the next time the row is drawn.
        image = loaded
        aspectRatio = ratioFor(loaded); MediaShapes.shared[url] = aspectRatio
        if let aspectRatio { onShape?(aspectRatio) }
        isLoading = false
    }

    /// Through the media engine (NV 3.5, E4): the copy at its own size, the
    /// host's small copy in Low data, a tap over 5 MB in Low data, retries,
    /// cancel off screen. A link that gives up is read from the author's
    /// vault on the mesh, as before.
    private func loadImage() async {
        if let image {
            // Drawn from memory on the first frame.
            if let ratio = ratioFor(image) { MediaShapes.shared[url] = ratio; onShape?(ratio) }
            return
        }
        loadFailed = false

        // A photo read by the note's own imeta hash is cached under that hash.
        let imetaSha256 = meshNote?.imetaSha256[url.absoluteString]
        let blobKey = imetaSha256.map { MeshMediaRouter.blobCacheKey(sha256: $0) }
        if let cached = MediaCacheService.shared.cachedImage(for: url)
            ?? blobKey.flatMap({ MediaCacheService.shared.cachedImage(for: $0) }) {
            show(cached)
            return
        }

        isLoading = true
        phase = .loading
        let request = Self.request(url: url, isThumbnail: isThumbnail, light: light, tapped: tapped)
        do {
            show(try await MediaEngine.shared.image(request, lowData: LightMediaMode.shared.lowData))
            return
        } catch MediaEngine.Failure.needsTap(let bytes) {
            isLoading = false
            waitsForTap = .some(bytes)
            return
        } catch {
            if Task.isCancelled { isLoading = false; return }
        }

        // The link gave up: the author's vault on the mesh, when the note is known.
        if let meshNote, let rescued = await MediaCacheService.shared.fetchData(
            url: url, meshAuthor: meshNote.author, imetaSha256: imetaSha256,
            onLookup: { phase = .meshLookup }
        ), let decoded = await ImageDownsampler.downsample(data: rescued.data, maxDimension: CGFloat(request.points)) {
            MediaCacheService.shared.cacheImage(decoded, for: rescued.cacheKey)
            show(decoded)
            return
        }
        // A failed photo draws MediaFailedPlaceholder, which says "Couldn't
        // reach the owner's vault" only for a `.fips` link, even after a
        // failed mesh try for an https one (3.0.1 #8).
        isLoading = false
        phase = .failed(after: phase, meshOnly: MediaCacheService.isMeshOnly(url))
        loadFailed = true
    }

    private func ratioFor(_ img: PlatformImage) -> CGFloat? { Self.ratioFor(img) }

    private static func ratioFor(_ img: PlatformImage) -> CGFloat? {
        let size = img.size
        guard size.width > 0, size.height > 0 else { return nil }
        return size.width / size.height
    }
}
