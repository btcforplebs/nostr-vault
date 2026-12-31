import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The media engine's sized copies (NV 3.5, E3): each picture kept once per
/// size bucket (MediaEngineRules.buckets), in memory and on disk, keyed by its
/// sha256 when the note gave one, else its link. A bigger copy serves a
/// smaller ask. Originals stay where they were (MediaCacheService's cache),
/// so the full-size viewer still finds them.
/// Disk: Library/Caches/media_engine/<bucket>/<key hash>, 200 MB, oldest out.
final class MediaPixelStore: @unchecked Sendable {
    static let shared = MediaPixelStore()

    static let maxDiskBytes: Int64 = 200 << 20

    private let memory: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 400
        // About 19 feed photos at 1280 px (Tron #3598 review).
        cache.totalCostLimit = 96 << 20
        return cache
    }()
    /// Where the sized copies live (Settings counts it in the cache size).
    let directory: URL
    private let io = DispatchQueue(label: "com.haven.media-pixel-store", qos: .utility)
    private var writesSinceTrim = 0

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("media_engine", isDirectory: true)
        // Once per launch too, so a short session still keeps the cap.
        io.async { [weak self] in self?.trim() }
    }

    /// A copy already in memory that covers `bucket`: for a view's first frame.
    func memoryImage(key: String, bucket: Int) -> PlatformImage? {
        for size in MediaEngineRules.servingBuckets(for: bucket) {
            if let image = memory.object(forKey: memoryKey(key, size)) { return image }
        }
        return nil
    }

    /// A copy that covers `bucket`, from memory or disk. Reads the disk:
    /// never on the main thread.
    func image(key: String, bucket: Int) async -> PlatformImage? {
        if let image = memoryImage(key: key, bucket: bucket) { return image }
        for size in MediaEngineRules.servingBuckets(for: bucket) {
            let file = path(key, size)
            guard let data = try? Data(contentsOf: file) else { continue }
            // Keep the file young for the trim.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            let image = size == bucket
                ? await Task.detached(priority: .userInitiated) { ImageDownsampler.decodedNow(data: data) }.value
                : await ImageDownsampler.downsample(data: data, maxPixels: bucket)
            if let image {
                remember(image, key: key, bucket: bucket)
                return image
            }
        }
        return nil
    }

    /// Shrinks `data` (an original) to `bucket`, keeps it, and returns it.
    func store(original data: Data, key: String, bucket: Int) async -> PlatformImage? {
        guard let image = await ImageDownsampler.downsample(data: data, maxPixels: bucket) else { return nil }
        remember(image, key: key, bucket: bucket)
        let file = path(key, bucket)
        io.async { [weak self] in
            guard let self, let encoded = Self.encode(image) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? encoded.write(to: file, options: .atomic)
            self.writesSinceTrim += 1
            if self.writesSinceTrim >= 50 {
                self.writesSinceTrim = 0
                self.trim()
            }
        }
        return image
    }

    /// Clear Cache: drops every sized copy.
    func clear() {
        memory.removeAllObjects()
        io.async { [directory] in try? FileManager.default.removeItem(at: directory) }
    }

    func handleMemoryPressure() { memory.removeAllObjects() }

    private func remember(_ image: PlatformImage, key: String, bucket: Int) {
        memory.setObject(image, forKey: memoryKey(key, bucket), cost: MediaCacheService.decodedCost(of: image))
    }

    private func memoryKey(_ key: String, _ bucket: Int) -> NSString { "\(bucket)|\(key)" as NSString }

    private func path(_ key: String, _ bucket: Int) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(bucket)", isDirectory: true).appendingPathComponent(name)
    }

    /// JPEG, or PNG when the picture has transparency.
    private static func encode(_ image: PlatformImage) -> Data? {
        #if os(macOS)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #else
        guard let cg = image.cgImage else { return nil }
        #endif
        let alpha = cg.alphaInfo
        let opaque = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
        let type = opaque ? UTType.jpeg : UTType.png
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Oldest files out until the store is under its cap (on `io`).
    private func trim() {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var files: [(URL, Int64, Date)] = []
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize else { continue }
            files.append((file, Int64(size), values.contentModificationDate ?? .distantPast))
            total += Int64(size)
        }
        guard total > Self.maxDiskBytes else { return }
        for (file, size, _) in files.sorted(by: { $0.2 < $1.2 }) {
            try? fm.removeItem(at: file)
            total -= size
            if total <= Self.maxDiskBytes * 3 / 4 { break }
        }
    }
}
