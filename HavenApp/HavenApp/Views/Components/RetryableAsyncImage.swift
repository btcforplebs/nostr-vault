import SwiftUI

/// A photo tile or chat photo, loaded through the media engine (NV 3.5, E3):
/// the copy at its own size, the host's small copy for grid tiles, a tap box
/// in Low data over 5 MB, a download that stops when the tile scrolls away,
/// retries 2 s / 8 s / 30 s, then "Try again". A photo whose link fails is
/// read from the author's vault on the mesh when the note is known.
/// Before, a stray AsyncImage started its own download on first draw and was
/// dropped a moment later, so the Media tab cut off and fetched most files
/// twice (baseline 2026-12-12: 29 of 56 downloads cut off).
struct RetryableAsyncImage: View {
    /// The note this photo belongs to, when the caller knows it: lets a
    /// photo whose URL fails be read from the author's vault on the mesh.
    @Environment(\.meshMediaNote) private var meshNote
    @ObservedObject private var light = LightMediaMode.shared
    let url: URL
    let contentMode: ContentMode
    var targetSize: CGSize? = nil
    /// False draws a still tile while loading. A grid of many cells skips a
    /// spinner per cell: each one is a UIKit view of its own to build and lay out.
    var showsSpinner: Bool = true
    /// True (chat photos): says "Try again" with a hint when it gives up.
    var retriesOnFailure: Bool = false
    /// Told the picture's size once it shows (a group bubble takes its shape).
    var onLoad: ((CGSize) -> Void)? = nil
    @State private var image: PlatformImage?
    @State private var phase: MeshMediaPhase = .loading
    @State private var waitsForTap: Int64?? = nil
    @State private var tapped = false
    @State private var attempt = 0

    init(url: URL, contentMode: ContentMode, targetSize: CGSize? = nil, showsSpinner: Bool = true,
         retriesOnFailure: Bool = false, onLoad: ((CGSize) -> Void)? = nil) {
        self.onLoad = onLoad
        self.url = url
        self.contentMode = contentMode
        self.targetSize = targetSize
        self.showsSpinner = showsSpinner
        self.retriesOnFailure = retriesOnFailure
        let request = MediaEngine.Request(url: url, purpose: Self.purpose(targetSize: targetSize, chat: retriesOnFailure),
                                          points: Self.points(targetSize))
        // Seed from memory for an instant first frame.
        _image = State(initialValue: MediaEngine.shared.memoryImage(request, lowData: LightMediaMode.shared.lowData)
                       ?? MediaCacheService.shared.cachedImage(for: url))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else if let bytes = waitsForTap {
                    MediaTapToLoad(bytes: bytes, compact: min(geo.size.width, geo.size.height) < 120) {
                        tapped = true
                        waitsForTap = nil
                        attempt += 1
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    ZStack {
                        Rectangle().fill(Color.gray.opacity(0.1))
                        if phase == .loading || phase == .meshLookup {
                            if showsSpinner { ProgressView().controlSize(.small) }
                            if phase == .meshLookup { MeshMediaStatusView(phase: phase) }
                        } else {
                            MeshMediaStatusView(phase: phase)
                            if retriesOnFailure { MediaRetryHint() }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    // Ahead of the tap of whatever holds it (a chat bubble opens the viewer).
                    .highPriorityGesture(TapGesture().onEnded { retry() },
                                         including: phase.isFailure ? .all : .subviews)
                }
            }
            // Runs while the tile is on screen; scrolling away cancels it, and
            // with it the download unless another view still wants the file.
            // Asks for the size actually drawn (Tron #3598 recheck).
            .task(id: attempt) { await load(drawn: Double(max(geo.size.width, geo.size.height))) }
        }
    }

    private func retry() {
        phase = .loading
        attempt += 1
    }

    private func request(drawn: Double) -> MediaEngine.Request {
        MediaEngine.Request(url: url, purpose: Self.purpose(targetSize: targetSize, chat: retriesOnFailure),
                            points: drawn > 0 ? drawn : Self.points(targetSize), tapped: tapped)
    }

    private func load(drawn: Double) async {
        if let image {
            onLoad?(image.size)
            return
        }
        // A photo read by its note's imeta hash over the mesh is cached under that hash.
        if let blobKey = meshBlobKey, let cached = MediaCacheService.shared.cachedImage(for: blobKey) {
            image = cached
            onLoad?(cached.size)
            return
        }
        do {
            let loaded = try await MediaEngine.shared.image(request(drawn: drawn), lowData: light.lowData)
            image = loaded
            onLoad?(loaded.size)
        } catch MediaEngine.Failure.needsTap(let bytes) {
            waitsForTap = .some(bytes)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            await rescueOverMesh()
        }
    }

    /// The link gave up: the author's vault on the mesh, when the note is known.
    private func rescueOverMesh() async {
        guard let meshNote else {
            phase = .failed(after: .loading, meshOnly: MediaCacheService.isMeshOnly(url))
            return
        }
        let result = await MediaCacheService.shared.fetchData(
            url: url, meshAuthor: meshNote.author, imetaSha256: meshImetaSha256,
            onLookup: { phase = .meshLookup }
        )
        if Task.isCancelled { return }
        if let result, let decoded = await decode(data: result.data) {
            MediaCacheService.shared.cacheImage(decoded, for: result.cacheKey)
            image = decoded
            onLoad?(decoded.size)
        } else {
            phase = .failed(after: phase, meshOnly: MediaCacheService.isMeshOnly(url))
        }
    }

    private var meshImetaSha256: String? { meshNote?.imetaSha256[url.absoluteString] }

    private var meshBlobKey: URL? { meshImetaSha256.map { MeshMediaRouter.blobCacheKey(sha256: $0) } }

    private func decode(data: Data) async -> PlatformImage? {
        await ImageDownsampler.downsample(data: data, maxDimension: CGFloat(Self.points(targetSize)))
    }

    /// A tile with a size is a grid tile; a chat photo says so; anything else
    /// draws like a feed photo.
    private static func purpose(targetSize: CGSize?, chat: Bool) -> MediaPolicy.PhotoPurpose {
        if chat { return .chat }
        return targetSize == nil ? .feed : .grid
    }

    /// The size asked before layout: the tile's, else a chat or post photo's
    /// 400 points (a phone's width).
    private static func points(_ targetSize: CGSize?) -> Double {
        guard let targetSize, targetSize.width > 0 || targetSize.height > 0 else { return 400 }
        return Double(max(targetSize.width, targetSize.height))
    }
}
