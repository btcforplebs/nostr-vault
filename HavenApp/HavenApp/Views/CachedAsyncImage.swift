import SwiftUI

struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL
    let content: (Image) -> Content
    let placeholder: () -> Placeholder
    /// Replaces the plain download when set (caches are still read first).
    /// Link previews pass PeerCheckedImageFetch so a page-chosen image gets
    /// the connected-peer check.
    let loader: (@Sendable (URL) async -> Data?)?
    /// A link card's picture: in Low data only one already here shows, a new
    /// one is not fetched (MediaPolicy.loadsDecor, NV 3.5 media engine E7).
    let decor: Bool

    @State private var cachedImage: PlatformImage? = nil
    @State private var isLoading = false
    @State private var id = UUID() // Force refresh if URL changes

    init(
        url: URL,
        decor: Bool = false,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder,
        loader: (@Sendable (URL) async -> Data?)? = nil
    ) {
        self.decor = decor
        self.loader = loader
        self.url = url
        self.content = content
        self.placeholder = placeholder
    }

    var body: some View {
        ZStack {
            if let platformImage = cachedImage {
                content(Image(platformImage: platformImage))
            } else {
                placeholder()
                    .onAppear {
                        load()
                    }
            }
        }
        .id(url) // Reset state when URL changes
    }

    private func load() {
        if isLoading { return }

        // 1. Check in-memory image cache (instant, no I/O)
        if let cached = MediaCacheService.shared.cachedImage(for: url) {
            self.cachedImage = cached
            return
        }

        // 2. Check disk cache + download on background queue (off main thread)
        isLoading = true
        let fetches = !decor || MediaPolicy.loadsDecor(lowData: LightMediaMode.shared.lowData)

        let operation = BlockOperation { [url, loader] in
            // Try disk cache first (now off main thread)
            if let data = MediaCacheService.shared.loadFromCache(url: url),
               let image = ImageDownsampler.decodedNow(data: data) {
                MediaCacheService.shared.cacheImage(image, for: url)
                DispatchQueue.main.async {
                    self.cachedImage = image
                    self.isLoading = false
                }
                return
            }

            // A `.fips` link is reachable only over the mesh; Low data skips a card picture.
            if MediaCacheService.isMeshOnly(url) || !fetches {
                DispatchQueue.main.async { self.isLoading = false }
                return
            }

            if let loader {
                Task.detached(priority: .utility) {
                    let data = await loader(url)
                    let image = data.flatMap(ImageDownsampler.decodedNow(data:))
                    if let data, let image {
                        MediaCacheService.shared.saveToCache(url: url, data: data)
                        MediaCacheService.shared.cacheImage(image, for: url)
                    }
                    DispatchQueue.main.async {
                        if let image { self.cachedImage = image }
                        self.isLoading = false
                    }
                }
                return
            }

            // Download if not cached
            let task = MediaSessionService.shared.session.dataTask(with: url) { data, response, error in
                defer {
                    DispatchQueue.main.async { self.isLoading = false }
                }

                guard let data = data, error == nil,
                      let image = ImageDownsampler.decodedNow(data: data) else {
                    return
                }

                // Save to caches
                MediaCacheService.shared.saveToCache(url: url, data: data)
                MediaCacheService.shared.cacheImage(image, for: url)

                // Update UI
                DispatchQueue.main.async {
                    self.cachedImage = image
                }
            }
            task.resume()
        }

        // Use the shared queue to avoid thread explosions
        MediaCacheService.shared.downloadQueue.addOperation(operation)
    }
}
