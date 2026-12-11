import SwiftUI

struct RetryableAsyncImage: View {
    @EnvironmentObject var configService: ConfigService
    /// The note this photo belongs to, when the caller knows it: lets a
    /// photo whose URL fails be read from the author's vault on the mesh.
    @Environment(\.meshMediaNote) private var meshNote
    let url: URL
    let contentMode: ContentMode
    var targetSize: CGSize? = nil
    /// False draws a still tile while loading. A grid of many cells skips a
    /// spinner per cell: each one is a UIKit view of its own to build and lay out.
    var showsSpinner: Bool = true
    /// True (chat photos): a failed load tries once more by itself, then
    /// says "Try again" and takes a tap (MediaLoadRetry).
    var retriesOnFailure: Bool = false
    @State private var failures = 0
    @State private var id = UUID()
    @State private var retryCount = 0
    @State private var cachedImage: PlatformImage?
    @State private var isLoading = false
    @State private var phase: MeshMediaPhase = .loading

    init(url: URL, contentMode: ContentMode, targetSize: CGSize? = nil, showsSpinner: Bool = true,
         retriesOnFailure: Bool = false) {
        self.url = url
        self.contentMode = contentMode
        self.targetSize = targetSize
        self.showsSpinner = showsSpinner
        self.retriesOnFailure = retriesOnFailure
        // Seed from in-memory cache for instant rendering
        _cachedImage = State(initialValue: MediaCacheService.shared.cachedImage(for: url))
        _isLoading = State(initialValue: false)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image = cachedImage {
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else if isLoading || phase != .loading {
                    ZStack {
                        Rectangle().fill(Color.gray.opacity(0.1))
                        if phase == .loading {
                            if showsSpinner { ProgressView().controlSize(.small) }
                        } else {
                            MeshMediaStatusView(phase: phase)
                            if retriesOnFailure { MediaRetryHint() }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    // Ahead of the tap of whatever holds it (a chat bubble opens the viewer).
                    .highPriorityGesture(TapGesture().onEnded { autoCache() },
                                         including: retriesOnFailure && phase.isFailure ? .all : .subviews)
                } else if MediaCacheService.isMeshOnly(url) {
                    // AsyncImage would resolve the `.fips` host itself.
                    Rectangle().fill(Color.gray.opacity(0.1))
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    AsyncImage(url: url, transaction: Transaction(animation: .default)) { phase in
                        switch phase {
                        case .empty:
                            ZStack {
                                Rectangle().fill(Color.gray.opacity(0.1))
                                if showsSpinner { ProgressView().controlSize(.small) }
                            }
                        case .success(let image):
                            image.resizable()
                                .aspectRatio(contentMode: contentMode)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                                .onAppear {
                                    // checkCache() will handle caching logic
                                }
                        case .failure:
                             ZStack {
                                Rectangle().fill(Color.havenPurplePale.opacity(0.3))
                                VStack(spacing: 6) {
                                    Image(systemName: "photo.fill.on.rectangle.fill")
                                        .font(.appSystem(size: 28))
                                        .foregroundColor(.accentText.opacity(0.8))

                                    VStack(spacing: 2) {
                                        Text("Media Missing")
                                            .font(.appSystem(size: 11, weight: .bold))
                                        Text("Error 404")
                                            .font(.appSystem(size: 9))
                                            .textCase(.uppercase)
                                    }
                                    .foregroundColor(.accentText)

                                    Button(action: {
                                        id = UUID()
                                        retryCount += 1
                                        checkCache()
                                    }) {
                                        Text("Try Again")
                                            .font(.appSystem(size: 10, weight: .bold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(Color.havenPurple)
                                            .foregroundColor(.onAccent)
                                            .cornerRadius(4)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.top, 4)
                                }
                                .padding(8)
                            }
                        @unknown default:
                            EmptyView()
                        }
                    }
                }
            }
        }
        .id(id)
        .onAppear {
            checkCache()
        }
    }

    private func checkCache() {
        // If we already have it from init (in-memory cache), we're done
        if cachedImage != nil { return }

        // A photo read by its note's imeta hash is cached under that hash.
        if let blobKey = meshBlobKey, let image = MediaCacheService.shared.cachedImage(for: blobKey) {
            cachedImage = image
            return
        }

        // 2. Try the disk cache (general cache or Blossom). Read off the main
        // thread: it reads the whole file and may hash it.
        Task {
            let url = url
            if let data = await Task.detached(priority: .userInitiated, operation: {
                MediaCacheService.shared.loadFromCache(url: url)
            }).value {
                if let image = await decode(data: data) {
                    self.cachedImage = image
                    // Cache in memory for next time
                    MediaCacheService.shared.cacheImage(image, for: url)
                    return
                }
            }
            await handleMissedCache()
        }
    }

    private func handleMissedCache() async {
        // 2. If it's a grid item (targetSize set) or not found, try fetching
        // Note: For local Blossom, fetchData just pulls from local server but does not re-cache
        if targetSize != nil || self.cachedImage == nil {
            autoCache()
        }
    }

    private func autoCache() {
        isLoading = true
        phase = .loading
        Task {
            if let (data, cacheKey) = await MediaCacheService.shared.fetchData(
                url: url, meshAuthor: meshNote?.author, imetaSha256: meshImetaSha256,
                onLookup: { phase = .meshLookup }
            ),
               let image = await decode(data: data) {
                await MainActor.run {
                    self.cachedImage = image
                    self.isLoading = false
                    // Cache in memory for next time
                    MediaCacheService.shared.cacheImage(image, for: cacheKey)
                }
            } else {
                let failedPhase = await MainActor.run { () -> MeshMediaPhase in
                    self.failures += 1
                    return .failed(after: phase, meshOnly: MediaCacheService.isMeshOnly(url))
                }
                // The first failure tries again by itself, the spinner still up.
                if retriesOnFailure, MediaLoadRetry.retriesItself(afterFailures: failures) {
                    try? await Task.sleep(nanoseconds: UInt64(MediaLoadRetry.autoRetryDelay * 1_000_000_000))
                    await MainActor.run { autoCache() }
                    return
                }
                await MainActor.run {
                    self.isLoading = false
                    self.phase = failedPhase
                }
            }
        }
    }

    private var meshImetaSha256: String? { meshNote?.imetaSha256[url.absoluteString] }

    private var meshBlobKey: URL? { meshImetaSha256.map { MeshMediaRouter.blobCacheKey(sha256: $0) } }

    nonisolated private func decode(data: Data) async -> PlatformImage? {
        if let targetSize = targetSize,
           let downsampled = await ImageDownsampler.downsample(data: data, maxDimension: max(targetSize.width, targetSize.height)) {
            return downsampled
        }
        return await Task.detached(priority: .utility) {
            PlatformImage(data: data)
        }.value
    }
}
