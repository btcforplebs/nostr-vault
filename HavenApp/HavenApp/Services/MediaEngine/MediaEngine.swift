import Foundation
import CoreGraphics

/// The front door for pictures (NV 3.5 media engine, E3). A view asks for
/// "this photo, for this purpose, this big"; the engine decides what to read
/// (MediaPolicy: the original, the host's small copy, or nothing until a
/// tap), finds it in the pixel store or the old disk cache, or downloads it
/// (MediaFetcher: one transfer per link, cancelled when the asking view goes
/// away, a 5 MB cap in Low data), retries 2 s / 8 s / 30 s, and keeps a copy
/// at the asked size. Plan: RESEARCH/NV_MEDIA_ENGINE_APPLE_PLAN_2026_12_12.md.
/// Android twin: `media/MediaEngine.kt`; web: `net/media-engine.js`.
final class MediaEngine: @unchecked Sendable {
    static let shared = MediaEngine()

    struct Request: Hashable, Sendable {
        let url: URL
        let purpose: MediaPolicy.PhotoPurpose
        /// Longest side the view draws, in points (0 = full size).
        let points: Double
        /// The user tapped "load": the original, whatever its size.
        var tapped: Bool = false
    }

    enum Failure: Error, Equatable {
        /// Waits for a tap (Low data, over 5 MB); the size when known.
        case needsTap(bytes: Int64?)
        /// Gave up after the retries, or the server refused.
        case failed
    }

    private let store = MediaPixelStore.shared
    private let fetcher = MediaFetcher.shared

    /// What the engine reads for `request` now: the link, and its store key.
    private func plan(_ request: Request, lowData: Bool) -> (source: MediaPolicy.PhotoSource, url: URL, key: String, bucket: Int, cap: Int64) {
        let hint = MediaHints.shared.hint(for: request.url)
        let source = MediaPolicy.photoSource(purpose: request.purpose, bytes: hint?.bytes,
                                             hasSmall: hint?.smallCopy != nil, lowData: lowData, tapped: request.tapped)
        let small = source == .small ? hint?.smallCopy : nil
        let url = small ?? request.url
        let key = MediaEngineRules.storeKey(url: url, sha256: small == nil ? hint?.sha256 : nil)
        let bucket = MediaEngineRules.bucket(forPoints: request.points)
        return (source, url, key, bucket, MediaPolicy.photoReadCap(source: source, lowData: lowData))
    }

    /// A copy already in memory: for a view's first frame, no waiting.
    func memoryImage(_ request: Request, lowData: Bool) -> PlatformImage? {
        let p = plan(request, lowData: lowData)
        if let image = store.memoryImage(key: p.key, bucket: p.bucket) { return image }
        // Another copy kept at this size (the small copy when the original is
        // already here, and the other way round).
        let original = plan(Request(url: request.url, purpose: .full, points: request.points), lowData: false)
        return store.memoryImage(key: original.key, bucket: p.bucket)
    }

    /// The picture, at the size asked. Cancelling the calling task (the view
    /// went away) stops its download unless another view still wants it.
    func image(_ request: Request, lowData: Bool) async throws -> PlatformImage {
        let p = plan(request, lowData: lowData)
        if let image = await store.image(key: p.key, bucket: p.bucket) { return image }
        if p.source != .small {
            // The original already here (pixel store or the old cache): never fetch again.
            if let image = await cachedOriginal(request.url, key: p.key, bucket: p.bucket) { return image }
        }
        if p.source == .tap {
            throw Failure.needsTap(bytes: MediaHints.shared.hint(for: request.url)?.bytes)
        }
        do {
            return try await download(p.url, key: p.key, bucket: p.bucket, cap: p.cap, keepsOriginal: p.source == .original)
        } catch Failure.failed where p.source == .small {
            // The small copy is gone: the original, by the same rules.
            try Task.checkCancellation()
            let original = Request(url: request.url, purpose: .full, points: request.points, tapped: request.tapped)
            let o = plan(original, lowData: lowData)
            let cap = lowData && !request.tapped ? MediaPolicy.lowDataPhotoCap : 0
            return try await download(o.url, key: o.key, bucket: o.bucket, cap: cap, keepsOriginal: true)
        }
    }

    private func cachedOriginal(_ url: URL, key: String, bucket: Int) async -> PlatformImage? {
        guard let data = await Task.detached(priority: .userInitiated, operation: {
            MediaCacheService.shared.loadFromCache(url: url)
        }).value else { return nil }
        return await store.store(original: data, key: key, bucket: bucket)
    }

    private func download(_ url: URL, key: String, bucket: Int, cap: Int64, keepsOriginal: Bool) async throws -> PlatformImage {
        let media = MediaCacheService.shared
        guard MediaEngineRules.fetchesItself(url, isLocal: media.isLocalURL(url), isMeshOnly: MediaCacheService.isMeshOnly(url)) else {
            // Local relay, mesh, blossom:, htree:, files: their own loader.
            guard let data = await media.fetchData(url: url) else { throw Failure.failed }
            try Task.checkCancellation()
            guard let image = await store.store(original: data, key: key, bucket: bucket) else { throw Failure.failed }
            return image
        }
        var failures = 0
        while true {
            do {
                let data = try await fetcher.data(from: url, cap: cap)
                guard let image = await store.store(original: data, key: key, bucket: bucket) else { throw Failure.failed }
                // The original stays where the full-size viewer looks for it.
                if keepsOriginal {
                    Task.detached(priority: .utility) { media.saveToCache(url: url, data: data) }
                }
                return image
            } catch MediaFetcher.Failure.tooBig(let bytes) {
                throw Failure.needsTap(bytes: bytes)
            } catch MediaFetcher.Failure.cancelled {
                throw CancellationError()
            } catch let failure as MediaFetcher.Failure {
                failures += 1
                let transient: Bool
                switch failure {
                case .status(let code): transient = MediaEngineRules.isTransient(status: code, urlErrorCode: nil)
                case .transport(let code): transient = MediaEngineRules.isTransient(status: nil, urlErrorCode: code)
                default: transient = false
                }
                guard transient, let delay = MediaEngineRules.retryDelay(afterFailures: failures) else { throw Failure.failed }
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    /// Clear Cache and memory pressure.
    func clear() { store.clear() }
}
