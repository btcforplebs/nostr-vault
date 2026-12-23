import Foundation

// MARK: - Data Model

struct LinkPreviewMetadata: Codable, Equatable {
    let url: URL
    let title: String?
    let description: String?
    let imageURL: URL?
    let siteName: String?
    /// The channel, for a YouTube video.
    var author: String? = nil
}

/// A link looked up before: its preview, or that it has none.
enum SavedLinkPreview {
    case found(LinkPreviewMetadata)
    case failed

    var metadata: LinkPreviewMetadata? {
        if case .found(let metadata) = self { return metadata }
        return nil
    }
}

// MARK: - LinkPreviewService

/// Fetches and caches OpenGraph metadata for URLs.
/// Uses the same patterns as MediaTypeDetector: memory cache, disk cache, and request coalescing.
class LinkPreviewService {
    static let shared = LinkPreviewService()

    // In-memory cache (auto-evicts under memory pressure)
    private let memoryCache = NSCache<NSString, Box>()
    // Disk cache directory
    private let cacheDirectory: URL
    // Request coalescing: avoid duplicate fetches for the same URL. When
    // every card waiting on a fetch has scrolled away, the fetch is cancelled.
    private var inFlightRequests: [URL: InFlight] = [:]
    private let lock = NSLock()
    // Negative cache: URLs that returned no useful OG data
    private var failedURLs: Set<String> = []
    /// Links with no saved preview file, so drawing a card again doesn't look
    /// on disk again.
    private var notOnDisk: Set<String> = []

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<LinkPreviewMetadata?, Never>
    }

    private struct InFlight {
        let token: UUID
        var task: Task<Void, Never>?
        var waiters: [Waiter]
    }

    /// Most of a page read for its OG tags; the tags sit in <head>.
    static let maxPageBytes = 50_000
    /// Some sites return different content for bots.
    static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    /// A page that trickles in slower than this is dropped.
    static let pageDeadline: TimeInterval = 15
    /// How long to wait for the connected-peer metrics after the read.
    static let metricsWait: TimeInterval = 2

    private final class Box {
        let value: LinkPreviewMetadata?
        init(_ value: LinkPreviewMetadata?) { self.value = value }
    }

    // OG meta tag patterns
    private static let ogPropertyRegex = try! NSRegularExpression(
        pattern: #"<meta\s+[^>]*property\s*=\s*["']og:(\w+)["'][^>]*content\s*=\s*["']([^"']*)["'][^>]*/?\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let ogContentFirstRegex = try! NSRegularExpression(
        pattern: #"<meta\s+[^>]*content\s*=\s*["']([^"']*)["'][^>]*property\s*=\s*["']og:(\w+)["'][^>]*/?\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let titleRegex = try! NSRegularExpression(
        pattern: #"<title[^>]*>([^<]+)</title>"#,
        options: .caseInsensitive
    )

    private init() {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            fatalError("Application Support directory unavailable")
        }
        let dbDir = appSupport
            .appendingPathComponent("Haven", isDirectory: true)
            .appendingPathComponent("haven_database", isDirectory: true)
        // v2: the v1 filenames were the first 32 characters of the URL, so every
        // link sharing a prefix shared a cached preview. Those files can never be
        // matched to a URL now, so the whole directory goes.
        self.cacheDirectory = dbDir.appendingPathComponent("link_previews_v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dbDir.appendingPathComponent("link_previews", isDirectory: true))

        memoryCache.countLimit = 200
    }

    // MARK: - Lock Helpers (synchronous, safe to call from async contexts)

    private func isURLFailed(_ urlString: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return failedURLs.contains(urlString)
    }

    private func markURLFailed(_ urlString: String) {
        lock.lock()
        defer { lock.unlock() }
        failedURLs.insert(urlString)
    }

    private func isKnownMissing(_ urlString: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return notOnDisk.contains(urlString)
    }

    private func setMissing(_ missing: Bool, _ urlString: String) {
        lock.lock()
        defer { lock.unlock() }
        if missing { notOnDisk.insert(urlString) } else { notOnDisk.remove(urlString) }
    }

    /// Adds a waiter for `url`. Returns the new fetch's token when the caller
    /// is the leader and should start the fetch, nil when it joined one.
    private func addWaiter(_ waiter: Waiter, for url: URL) -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        if var entry = inFlightRequests[url] {
            entry.waiters.append(waiter)
            inFlightRequests[url] = entry
            return nil
        }
        let token = UUID()
        inFlightRequests[url] = InFlight(token: token, task: nil, waiters: [waiter])
        return token
    }

    private func setTask(_ task: Task<Void, Never>, for url: URL, token: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard inFlightRequests[url]?.token == token else { return }
        inFlightRequests[url]?.task = task
    }

    /// The waiters of the fetch `token`; empty when that fetch was cancelled
    /// (a newer fetch for the URL keeps its own waiters).
    private func takeWaiters(for url: URL, token: UUID) -> [Waiter] {
        lock.lock()
        defer { lock.unlock() }
        guard inFlightRequests[url]?.token == token else { return [] }
        return inFlightRequests.removeValue(forKey: url)?.waiters ?? []
    }

    /// A card went away: it stops waiting, and the fetch stops when no card
    /// is left waiting on it.
    private func cancelWaiter(_ id: UUID, for url: URL) {
        lock.lock()
        guard var entry = inFlightRequests[url],
              let index = entry.waiters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let waiter = entry.waiters.remove(at: index)
        var orphaned: Task<Void, Never>?
        if entry.waiters.isEmpty {
            inFlightRequests.removeValue(forKey: url)
            orphaned = entry.task
        } else {
            inFlightRequests[url] = entry
        }
        lock.unlock()
        orphaned?.cancel()
        waiter.continuation.resume(returning: nil)
    }

    // MARK: - Public API

    /// What is already known about a link, with no request and no waiting, so
    /// a card can draw it on its first frame. Nil when it has to be fetched.
    /// Reads at most one small file per link, once.
    func savedPreview(for url: URL) -> SavedLinkPreview? {
        guard LinkPreviewSettings.isEnabled else { return nil }
        guard PrivateHostGuard.allows(url) else { return .failed }
        let key = url.absoluteString as NSString
        if let cached = memoryCache.object(forKey: key) {
            return cached.value.map(SavedLinkPreview.found) ?? .failed
        }
        if isURLFailed(url.absoluteString) { return .failed }
        if isKnownMissing(url.absoluteString) { return nil }
        guard let saved = loadFromDisk(for: url) else {
            setMissing(true, url.absoluteString)
            return nil
        }
        memoryCache.setObject(Box(saved), forKey: key)
        return .found(saved)
    }

    /// Fetches OpenGraph metadata for a URL. Returns cached data when available.
    func fetchMetadata(for url: URL) async -> LinkPreviewMetadata? {
        // Off in Privacy: no request of any kind. Private hosts: never.
        guard LinkPreviewSettings.isEnabled, PrivateHostGuard.allows(url) else { return nil }
        let key = url.absoluteString as NSString

        // 1. Memory cache
        if let cached = memoryCache.object(forKey: key) {
            return cached.value
        }

        // 2. Disk cache
        if let diskCached = loadFromDisk(for: url) {
            memoryCache.setObject(Box(diskCached), forKey: key)
            return diskCached
        }

        // 3. Negative cache check
        if isURLFailed(url.absoluteString) {
            return nil
        }

        // 4. Fetch with coalescing
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Already gone (the card scrolled away first): no fetch.
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                guard let token = addWaiter(Waiter(id: id, continuation: continuation), for: url) else { return }

                // We're the leader — start the fetch
                let task = Task.detached(priority: .utility) { [weak self] in
                    guard let self = self else { return }
                    let (metadata, keep) = await self.fetch(url)

                    // Cancelled because every card left: cache nothing, the
                    // next card asks again.
                    if Task.isCancelled { return }

                    // Cache the result. A YouTube card built without its title
                    // stays in memory only, so the next launch asks again.
                    self.memoryCache.setObject(Box(metadata), forKey: key)
                    if let metadata = metadata {
                        if keep { self.saveToDisk(metadata, for: url) }
                    } else {
                        self.markURLFailed(url.absoluteString)
                    }

                    for waiter in self.takeWaiters(for: url, token: token) {
                        waiter.continuation.resume(returning: metadata)
                    }
                }
                setTask(task, for: url, token: token)
            }
        } onCancel: {
            self.cancelWaiter(id, for: url)
        }
    }

    // MARK: - Fetching

    /// The preview, and whether it is complete enough to keep on disk.
    private func fetch(_ url: URL) async -> (LinkPreviewMetadata?, Bool) {
        if let videoId = YouTubeLink.videoId(from: url) {
            return await fetchYouTube(url, videoId: videoId)
        }
        guard let host = url.host, PrivateHostGuard.resolvesPublic(host) else { return (nil, false) }
        let metadata = await fetchOGMetadata(for: url)
        return (metadata, true)
    }

    /// The thumbnail comes from the video ID with no lookup; the title and
    /// channel from YouTube's oEmbed JSON, sent with no cookies or referrer.
    /// If that fails the card keeps the thumbnail, titled "YouTube".
    private func fetchYouTube(_ url: URL, videoId: String) async -> (LinkPreviewMetadata?, Bool) {
        var request = URLRequest(url: YouTubeLink.oEmbedURL(videoId: videoId))
        request.timeoutInterval = 10
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var parsed: (title: String, author: String?)?
        if let (data, response) = try? await MediaSessionService.shared.session.data(for: request, delegate: PeerCheckingDelegate()),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            parsed = YouTubeLink.parseOEmbed(data)
        }
        let metadata = LinkPreviewMetadata(
            url: url,
            title: parsed?.title ?? "YouTube",
            description: nil,
            imageURL: YouTubeLink.thumbnailURL(videoId: videoId),
            siteName: "YouTube",
            author: parsed?.author
        )
        return (metadata, parsed != nil)
    }

    private func fetchOGMetadata(for url: URL) async -> LinkPreviewMetadata? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        // Some sites return different content for bots; use a browser-like UA
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")

        do {
            // The name was checked before this, but URLSession looks it up
            // again; drop the page unless the address it connected to (and
            // every redirect hop's) was public too.
            let peerCheck = PeerCheckingDelegate()
            // Streamed: the type is checked on the response before any of
            // the body is read, and reading stops at `maxPageBytes`. A link
            // to an APK, an ISO or a radio stream was downloaded whole into
            // memory before (crash review R1).
            let (bytes, response) = try await MediaSessionService.shared.session.bytes(for: request, delegate: peerCheck)
            defer { bytes.task.cancel() }

            // Only read HTML responses. Nothing from the response is used
            // until the peer check below passes.
            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode),
                  let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type"),
                  contentType.lowercased().contains("text/html") else {
                return nil
            }

            let htmlData = try await Self.readPrefix(of: bytes, limit: Self.maxPageBytes, deadline: Self.pageDeadline)

            // The peer check needs the task's metrics, which arrive only when
            // the task ends: end it, then wait for them (fails closed).
            bytes.task.cancel()
            await peerCheck.waitForPeers(timeout: Self.metricsWait)
            guard peerCheck.peersWerePublic else { return nil }

            guard let html = String(data: htmlData, encoding: .utf8)
                    ?? String(data: htmlData, encoding: .isoLatin1) else {
                return nil
            }

            guard let parsed = parseOGTags(from: html, sourceURL: url) else { return nil }
            // The page picks the image URL, so it gets the same host check
            // before the card loads it.
            guard let image = parsed.imageURL else { return parsed }
            if PrivateHostGuard.allows(image), let host = image.host, PrivateHostGuard.resolvesPublic(host) {
                return parsed
            }
            return LinkPreviewMetadata(url: parsed.url, title: parsed.title, description: parsed.description,
                                       imageURL: nil, siteName: parsed.siteName)
        } catch {
            return nil
        }
    }

    /// Reads at most `limit` bytes, and gives up (throws) once `deadline`
    /// seconds pass or the task is cancelled. A timer cancels the transfer at
    /// the deadline, so a server dripping a byte every few seconds (under
    /// the idle timeout) cannot hold the read open; the time and the
    /// cancel flag are also checked on every byte.
    static func readPrefix(of bytes: URLSession.AsyncBytes, limit: Int, deadline: TimeInterval) async throws -> Data {
        let transfer = bytes.task
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
            if !Task.isCancelled { transfer.cancel() }
        }
        defer { timer.cancel() }
        let end = Date().addingTimeInterval(deadline)
        return try await withTaskCancellationHandler {
            var data = Data()
            // Not `limit`: a feed read (`PodcastFeedLoader`) caps at 32 MB.
            data.reserveCapacity(min(limit, 256 * 1024))
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
                try Task.checkCancellation()
                if Date() >= end { throw CancellationError() }
            }
            return data
        } onCancel: {
            transfer.cancel()
        }
    }

    private func parseOGTags(from html: String, sourceURL: URL) -> LinkPreviewMetadata? {
        let ns = html as NSString
        let range = NSRange(location: 0, length: ns.length)
        var ogData: [String: String] = [:]

        // Parse <meta property="og:X" content="Y">
        for match in Self.ogPropertyRegex.matches(in: html, range: range) {
            let property = ns.substring(with: match.range(at: 1)).lowercased()
            let content = ns.substring(with: match.range(at: 2))
            if !content.isEmpty {
                ogData[property] = content
            }
        }

        // Parse <meta content="Y" property="og:X"> (reversed attribute order)
        for match in Self.ogContentFirstRegex.matches(in: html, range: range) {
            let content = ns.substring(with: match.range(at: 1))
            let property = ns.substring(with: match.range(at: 2)).lowercased()
            if !content.isEmpty && ogData[property] == nil {
                ogData[property] = content
            }
        }

        // Fallback: <title> tag
        var fallbackTitle: String?
        if let match = Self.titleRegex.firstMatch(in: html, range: range) {
            fallbackTitle = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let title = ogData["title"] ?? fallbackTitle
        let description = ogData["description"]
        let siteName = ogData["site_name"]

        // Require at least a title for a useful preview
        guard title != nil else { return nil }

        var imageURL: URL?
        if let imageString = ogData["image"], !imageString.isEmpty {
            if imageString.hasPrefix("http") {
                imageURL = URL(string: imageString)
            } else if imageString.hasPrefix("//") {
                imageURL = URL(string: "https:" + imageString)
            } else if imageString.hasPrefix("/") {
                // Relative URL — resolve against source
                var components = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false)
                components?.path = imageString
                components?.query = nil
                imageURL = components?.url
            }
        }

        // OG values are HTML attribute contents, so they arrive encoded
        // ("Bob&#39;s blog"). Decode before they reach a Text view.
        return LinkPreviewMetadata(
            url: sourceURL,
            title: title.map(HTMLEntities.decode),
            description: description.map(HTMLEntities.decode),
            imageURL: imageURL,
            siteName: siteName.map(HTMLEntities.decode)
        )
    }

    // MARK: - Disk Cache

    private func cacheFilePath(for url: URL) -> URL {
        cacheDirectory.appendingPathComponent(LinkPreviewCacheKey.filename(for: url))
    }

    private func loadFromDisk(for url: URL) -> LinkPreviewMetadata? {
        let path = cacheFilePath(for: url)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }

        // Expire after 7 days
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
           let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) > 7 * 24 * 3600 {
            try? FileManager.default.removeItem(at: path)
            return nil
        }

        guard let data = try? Data(contentsOf: path),
              let metadata = try? JSONDecoder().decode(LinkPreviewMetadata.self, from: data) else {
            return nil
        }
        return metadata
    }

    private func saveToDisk(_ metadata: LinkPreviewMetadata, for url: URL) {
        let path = cacheFilePath(for: url)
        guard let data = try? JSONEncoder().encode(metadata) else { return }
        try? data.write(to: path, options: .atomic)
        setMissing(false, url.absoluteString)
    }
}
