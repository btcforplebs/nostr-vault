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
    /// the time of the ones dropped).
    static let maxFrames = 240
    /// Most pixels kept across all frames (frames x width x height). The
    /// export measured about 15 bytes per frame pixel at its peak (decoded
    /// frames plus every frame `CGImageDestination` holds until it
    /// finalizes), so 25 Mpx is roughly 375 MB. A tall or long GIF is
    /// decoded narrower, then with fewer frames, to stay inside it.
    static let maxTotalPixels: CGFloat = 25_000_000
    /// Narrowest a GIF is shrunk to before frames are dropped instead.
    static let minWidth: CGFloat = 160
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

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? CGFloat) ?? maxWidth
        let height = (props?[kCGImagePropertyPixelHeight] as? CGFloat) ?? maxWidth
        let (stride, shrink) = plan(count: count, width: width, height: height)
        // Thumbnail size is the longest side.
        let longest = Int((max(width, height) * shrink).rounded())
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, longest),
        ]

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

    /// Which frames to keep (every `stride`th) and how much to shrink them,
    /// so frames x width x height stays inside `maxTotalPixels`: at most
    /// `maxWidth` wide, narrower first, then fewer frames once it would go
    /// under `minWidth`.
    static func plan(count: Int, width: CGFloat, height: CGFloat) -> (stride: Int, shrink: CGFloat) {
        let w = max(1, width), h = max(1, height)
        var stride = max(1, Int((Double(count) / Double(maxFrames)).rounded(.up)))
        while true {
            let kept = CGFloat((count + stride - 1) / stride)
            let fit = (maxTotalPixels / (kept * w * h)).squareRoot()
            let shrink = min(1, maxWidth / w, fit)
            if w * shrink >= min(w, minWidth) || kept <= 2 { return (stride, shrink) }
            stride += 1
        }
    }

    /// The part of the running time frames `index..<index+stride` cover, as
    /// fractions: a caption shows on a frame when its range overlaps this.
    func span(ofFrame index: Int, stride: Int = 1) -> ClosedRange<Double> {
        guard duration > 0, starts.indices.contains(index) else { return 0...0 }
        let end = index + max(1, stride)
        let upper = end < starts.count ? starts[end] / duration : 1
        return starts[index] / duration...upper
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
