#if os(iOS)
import UIKit

/// The last few played GIFs, kept decoded so a GIF that scrolls away and
/// back shows at once instead of being read and decoded again (NV media
/// leave #2, RESEARCH/NV_SCROLL_MEDIA_LEAVE_2026_12_31.md). Keyed by link and
/// frame size. Capped by count and by decoded bytes, oldest out first, and
/// emptied on a memory warning. Main thread only.
@MainActor
final class AnimatedGIFCache {
    static let shared = AnimatedGIFCache()

    static let countLimit = 4
    /// Two GIFs at the per-GIF frame budget (24 MB), or more small ones.
    static let byteLimit = 48 << 20

    private struct Entry {
        let image: UIImage
        let bytes: Int
    }

    private var entries: [String: Entry] = [:]
    /// Oldest first.
    private var order: [String] = []
    private var total = 0
    private var memoryWatch: NSObjectProtocol?

    private init() {
        memoryWatch = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AnimatedGIFCache.shared.removeAll() }
        }
    }

    static func key(_ url: URL, maxPixelSize: Int) -> String { "\(maxPixelSize)|\(url.absoluteString)" }

    func image(for key: String) -> UIImage? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry.image
    }

    /// Keeps an animated image. One bigger than the whole cap is not kept.
    func store(_ image: UIImage, for key: String) {
        let bytes = Self.decodedBytes(image)
        guard bytes <= Self.byteLimit else { return }
        if let old = entries.removeValue(forKey: key) {
            total -= old.bytes
            order.removeAll { $0 == key }
        }
        entries[key] = Entry(image: image, bytes: bytes)
        order.append(key)
        total += bytes
        while order.count > Self.countLimit || total > Self.byteLimit, let oldest = order.first {
            order.removeFirst()
            if let gone = entries.removeValue(forKey: oldest) { total -= gone.bytes }
        }
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
        total = 0
    }

    private func touch(_ key: String) {
        guard let index = order.firstIndex(of: key), index != order.count - 1 else { return }
        order.remove(at: index)
        order.append(key)
    }

    /// Every frame's pixels: frame count times one frame's bytes.
    static func decodedBytes(_ image: UIImage) -> Int {
        let frames = image.images ?? [image]
        guard let cg = frames.first?.cgImage else { return 0 }
        return frames.count * cg.bytesPerRow * cg.height
    }
}
#endif
