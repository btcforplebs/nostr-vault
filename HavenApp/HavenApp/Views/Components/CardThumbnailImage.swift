import SwiftUI

/// A link, YouTube or article card's picture, decoded no bigger than it
/// draws. `CachedAsyncImage` decoded these full size: a 4000 px og:image
/// held ~64 MB to fill a 72-pt square (crash review, Tron code #7).
/// The bytes share the media disk cache; the small decode is kept in the
/// memory cache under its own key, so a full-size user of the same URL
/// never gets the thumbnail.
struct CardThumbnailImage<Placeholder: View>: View {
    let url: URL
    /// The longest side the card draws, in points.
    let maxSide: CGFloat
    /// A link card's picture: in Low data only one already here shows
    /// (MediaPolicy.loadsDecor).
    var decor: Bool = false
    /// Replaces the plain download (link cards pass PeerCheckedImageFetch).
    var loader: (@Sendable (URL) async -> Data?)? = nil
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                placeholder()
            }
        }
        // Cancelled when the card leaves the screen.
        .task(id: url) { await load() }
    }

    private func load() async {
        image = nil
        let key = Self.memoryKey(url, maxSide: maxSide)
        if let cached = MediaCacheService.shared.cachedImage(for: key) {
            image = cached
            return
        }
        let fetches = !decor || MediaPolicy.loadsDecor(lowData: LightMediaMode.shared.lowData)
        let url = url
        let loader = loader
        let work = Task.detached(priority: .utility) { () -> Data? in
            if let data = MediaCacheService.shared.loadFromCache(url: url) { return data }
            // A `.fips` link is reachable only over the mesh; Low data skips a card picture.
            if MediaCacheService.isMeshOnly(url) || !fetches { return nil }
            let fetched: Data?
            if let loader {
                fetched = await loader(url)
            } else {
                fetched = await Self.download(url)
            }
            if let fetched, !Task.isCancelled { MediaCacheService.shared.saveToCache(url: url, data: fetched) }
            return fetched
        }
        // The card left the screen: the download stops too.
        let data = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard let data, !Task.isCancelled else { return }
        guard let decoded = await ImageDownsampler.downsample(data: data, maxDimension: maxSide),
              !Task.isCancelled else { return }
        MediaCacheService.shared.cacheImage(decoded, for: key)
        image = decoded
    }

    private static func download(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await MediaSessionService.shared.session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !data.isEmpty, data.count <= PeerCheckedImageFetch.maxBytes else { return nil }
        return data
    }

    /// The memory-cache key for one decode size.
    static func memoryKey(_ url: URL, maxSide: CGFloat) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = "nv-card-\(Int(maxSide))"
        return components?.url ?? url
    }
}
