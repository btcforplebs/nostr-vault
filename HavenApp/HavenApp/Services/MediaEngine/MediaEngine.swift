import Foundation
import CoreGraphics
import CryptoKit
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
        /// Feed prefetch: behind what is on screen.
        var background: Bool = false
    }

    enum Failure: Error, Equatable {
        /// Waits for a tap (Low data, over 5 MB); the size when known.
        case needsTap(bytes: Int64?)
        /// Gave up after the retries, or the server refused.
        case failed
    }

    /// The main screen's scale: read on the main thread, and kept from the
    /// first main-thread read. Off main before that: 2 (Tron #3598 recheck).
    static var screenScale: Double {
        if let known = knownScale.withLock({ $0 }) { return known }
        guard Thread.isMainThread else { return 2 }
        let scale = MainActor.assumeIsolated {
            #if os(macOS)
            Double(NSScreen.main?.backingScaleFactor ?? 2)
            #else
            Double(UIScreen.main.scale)
            #endif
        }
        knownScale.withLock { $0 = scale }
        return scale
    }
    private static let knownScale = OSAllocatedUnfairLock<Double?>(initialState: nil)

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
        let bucket = MediaEngineRules.bucket(forPoints: request.points, scale: Self.screenScale)
        return (source, url, key, bucket, MediaPolicy.photoReadCap(source: source, lowData: lowData, tapped: request.tapped))
    }

    /// A copy already in memory: for a view's first frame, no waiting.
    func memoryImage(_ request: Request, lowData: Bool) -> PlatformImage? {
        let p = plan(request, lowData: lowData)
        if let image = store.memoryImage(key: p.key, bucket: p.bucket) { return image }
        // Another copy kept at this size (the small copy when the original is
        // already here, and the other way round).
        let original = plan(Request(url: request.url, purpose: .full, points: request.points), lowData: false)
        if let image = store.memoryImage(key: original.key, bucket: p.bucket) { return image }
        // Kept by its link when the bytes didn't match the note's `x`.
        return store.memoryImage(key: MediaEngineRules.storeKey(url: request.url, sha256: nil), bucket: p.bucket)
    }

    /// The picture, at the size asked. Cancelling the calling task (the view
    /// went away) stops its download unless another view still wants it.
    func image(_ request: Request, lowData: Bool) async throws -> PlatformImage {
        let p = plan(request, lowData: lowData)
        if let image = await store.image(key: p.key, bucket: p.bucket) { return image }
        // Kept by its link when the bytes didn't match the note's `x`.
        let linkKey = MediaEngineRules.storeKey(url: p.url, sha256: nil)
        if linkKey != p.key, let image = await store.image(key: linkKey, bucket: p.bucket) { return image }
        if p.source != .small {
            // The original already here (pixel store or the old cache): never fetch again.
            if let image = await cachedOriginal(request.url, key: p.key, bucket: p.bucket) { return image }
        }
        if p.source == .tap {
            throw Failure.needsTap(bytes: MediaHints.shared.hint(for: request.url)?.bytes)
        }
        // Low data, an original of unknown size: ask the server first (one
        // HEAD, remembered), so a big file waits for a tap without a byte read.
        if p.cap > 0, MediaHints.shared.hint(for: request.url)?.bytes == nil,
           let bytes = await sizeFromServer(request.url), bytes > p.cap {
            throw Failure.needsTap(bytes: bytes)
        }
        do {
            return try await download(p.url, key: p.key, bucket: p.bucket, cap: p.cap, keepsOriginal: p.source == .original,
                                      background: request.background)
        } catch Failure.failed where p.source == .small {
            // The small copy is gone: the original, by the same rules.
            try Task.checkCancellation()
            let original = Request(url: request.url, purpose: .full, points: request.points, tapped: request.tapped)
            let o = plan(original, lowData: lowData)
            let cap = MediaPolicy.photoReadCap(source: .original, lowData: lowData, tapped: request.tapped)
            return try await download(o.url, key: o.key, bucket: o.bucket, cap: cap, keepsOriginal: true,
                                      background: request.background)
        }
    }

    /// The file's size by HEAD (MediaSizeLookup), keyed by its sha256 when
    /// the note or the link gives one, else by the link's own hash.
    private func sizeFromServer(_ url: URL) async -> Int64? {
        guard MediaEngineRules.fetchesItself(url, isLocal: MediaCacheService.shared.isLocalURL(url),
                                             isMeshOnly: MediaCacheService.isMeshOnly(url)) else { return nil }
        let key = MediaHints.shared.hint(for: url)?.sha256 ?? MediaItemSize.blossomHash(in: url)
            ?? SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return await MediaSizeLookup.shared.size(hash: key, url: url)
    }

    private func cachedOriginal(_ url: URL, key: String, bucket: Int) async -> PlatformImage? {
        guard let data = await Task.detached(priority: .userInitiated, operation: {
            MediaCacheService.shared.loadFromCache(url: url)
        }).value else { return nil }
        return await store.store(original: data, key: Self.verifiedKey(key, data: data, url: url), bucket: bucket)
    }

    /// The `x-<sha256>` key only when the bytes really hash to it; else the
    /// link's own key. Any note can claim any `x`, and a copy kept under a
    /// claimed hash would show for every other note naming that hash, even
    /// after a relaunch (Tron #3598 review).
    static func verifiedKey(_ key: String, data: Data, url: URL) -> String {
        guard key.hasPrefix("x-") else { return key }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return key == "x-" + actual ? key : MediaEngineRules.storeKey(url: url, sha256: nil)
    }

    private func download(_ url: URL, key: String, bucket: Int, cap: Int64, keepsOriginal: Bool,
                          background: Bool = false) async throws -> PlatformImage {
        let media = MediaCacheService.shared
        guard MediaEngineRules.fetchesItself(url, isLocal: media.isLocalURL(url), isMeshOnly: MediaCacheService.isMeshOnly(url)) else {
            // Local relay, mesh, blossom:, htree:, files: their own loader.
            guard let data = await media.fetchData(url: url, priority: background ? .low : .normal) else { throw Failure.failed }
            try Task.checkCancellation()
            guard let image = await store.store(original: data, key: Self.verifiedKey(key, data: data, url: url),
                                                bucket: bucket) else { throw Failure.failed }
            return image
        }
        var failures = 0
        while true {
            do {
                let data = try await fetcher.data(from: url, cap: cap, background: background)
                guard let image = await store.store(original: data, key: Self.verifiedKey(key, data: data, url: url),
                                                    bucket: bucket) else { throw Failure.failed }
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
