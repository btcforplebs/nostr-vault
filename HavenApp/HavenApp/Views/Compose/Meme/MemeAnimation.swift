import Foundation
import ImageIO

/// An animated GIF (or animated WebP) decoded for the meme editor: every
/// frame at most `maxWidth` wide, with its own display time. The editor
/// plays these and the exported GIF is drawn from them, so the preview is
/// the same pixels the upload gets.
struct MemeAnimation {
    let frames: [CGImage]
    /// Seconds each frame stays up, one per frame.
    let delays: [Double]
    /// Where each frame starts, in seconds from the beginning.
    let starts: [Double]
    let duration: Double

    /// Widest frame kept; the exported GIF is no wider.
    static let maxWidth: CGFloat = 480
    /// Longest GIFs are thinned to this many frames (each kept frame takes
    /// the time of the ones dropped), so memory stays near 200 MB at worst.
    static let maxFrames = 240
    /// Browsers show a delay under 20 ms as 100 ms; match them, so the GIF
    /// plays here at the speed it plays in a feed.
    static let minDelay = 0.02
    static let shortDelayStandIn = 0.1

    init(frames: [CGImage], delays: [Double]) {
        self.frames = frames
        self.delays = delays
        var starts: [Double] = []
        var t = 0.0
        for delay in delays { starts.append(t); t += delay }
        self.starts = starts
        duration = t
    }

    var size: CGSize { CGSize(width: frames.first?.width ?? 1, height: frames.first?.height ?? 1) }

    /// The frame on screen at `time` seconds.
    func frameIndex(at time: Double) -> Int {
        guard !starts.isEmpty else { return 0 }
        // Last start at or before `time`.
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= time { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Where frame `index` starts, as a fraction of the running time: the
    /// value captions are timed against.
    func progress(ofFrame index: Int) -> Double {
        guard duration > 0, starts.indices.contains(index) else { return 0 }
        return starts[index] / duration
    }

    /// Decodes `data` when it holds more than one frame; nil for a still
    /// picture, which the editor treats as a PNG meme.
    static func decode(_ data: Data) -> MemeAnimation? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }

        // Thumbnail size is the longest side; pick it so the width lands at
        // `maxWidth` (or the GIF's own width when smaller).
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? CGFloat) ?? maxWidth
        let height = (props?[kCGImagePropertyPixelHeight] as? CGFloat) ?? maxWidth
        let shrink = min(1, maxWidth / max(1, width))
        let longest = Int((max(width, height) * shrink).rounded())
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, longest),
        ]

        let stride = max(1, Int((Double(count) / Double(maxFrames)).rounded(.up)))
        var frames: [CGImage] = []
        var delays: [Double] = []
        for index in Swift.stride(from: 0, to: count, by: stride) {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { continue }
            let span = index..<min(count, index + stride)
            frames.append(frame)
            delays.append(span.reduce(0) { $0 + delay(source, at: $1) })
        }
        guard frames.count > 1 else { return nil }
        return MemeAnimation(frames: frames, delays: delays)
    }

    /// A frame's delay from its GIF or WebP properties, unclamped first.
    static func delay(_ source: CGImageSource, at index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let dictionaries: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]
        for (key, unclamped, clamped) in dictionaries {
            guard let dict = props?[key] as? [CFString: Any] else { continue }
            let value = (dict[unclamped] as? Double) ?? (dict[clamped] as? Double) ?? 0
            return value < minDelay ? shortDelayStandIn : value
        }
        return shortDelayStandIn
    }
}

extension MemeAnimation {
    enum LoadError: LocalizedError {
        case notAnimated
        var errorDescription: String? { "That GIF couldn't be opened. Pick another." }
    }

    /// Fetches a picked GIF through the GIF service (its registered client,
    /// size cap and GIF/WebP check) and decodes its frames off the main thread.
    static func load(from url: URL) async throws -> MemeAnimation {
        let file = try await NostrBuildGifService.download(url)
        let data = file.data
        guard let animation = await Task.detached(priority: .userInitiated, operation: { decode(data) }).value else {
            throw LoadError.notAnimated
        }
        return animation
    }
}
