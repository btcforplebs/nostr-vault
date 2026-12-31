import Combine
import SwiftUI
import ImageIO
#if os(macOS)
import AppKit
import IOSurface
#else
import UIKit
#endif

struct ImageDownsampler {
    /// Downsamples image data to a specific maximum dimension using ImageIO.
    /// This avoids decoding the full image into memory.
    static func downsample(data: Data, maxDimension: CGFloat) async -> PlatformImage? {
        // Capture scale on the main actor before entering the detached task.
        // UIScreen.main is @MainActor in Swift 6 and cannot be accessed from a detached task.
        #if os(macOS)
        let scale: CGFloat = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2.0 }
        #else
        let scale: CGFloat = await MainActor.run { UIScreen.main.scale }
        #endif
        return await downsample(data: data, maxPixels: Int(maxDimension * scale))
    }

    /// Downsamples image data so its longest side is at most `maxPixels`
    /// pixels (no screen scale applied).
    static func downsample(data: Data, maxPixels: Int) async -> PlatformImage? {
        return await Task.detached(priority: .utility) {
            // Create an image source from the data
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
                return nil
            }
            
            let maxPixelSize = maxPixels
            
            let downsampleOptions = [
                kCGImageSourceCreateThumbnailFromImageAlways: kCFBooleanTrue,
                kCGImageSourceCreateThumbnailWithTransform: kCFBooleanTrue, 
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize as NSNumber,
                // Decode here, off main, not when Core Animation first draws it.
                kCGImageSourceShouldCacheImmediately: kCFBooleanTrue
            ] as CFDictionary
            
            if CGImageSourceGetCount(source) < 1 {
                return nil
            }
            
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions) else {
                return nil
            }
            
            #if os(macOS)
            return NSImage(cgImage: cgImage, size: .zero)
            #else
            return UIImage(cgImage: cgImage)
            #endif
        }.value
    }

    /// `PlatformImage(data:)`, but decoded now on the calling thread. A plain
    /// `UIImage(data:)` only reads the header; its pixels are then decoded on
    /// the main thread when Core Animation first draws it. Call off main.
    static func decodedNow(data: Data) -> PlatformImage? {
        #if os(macOS)
        return NSImage(data: data)
        #else
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
        #endif
    }

    /// Downsamples to the main screen's larger dimension — the most a
    /// full-screen view can display. Decoding beyond that only burns memory
    /// (a 48 MP photo is ~190 MB decoded). Returns nil if ImageIO can't read
    /// the data; callers fall back to a plain decode.
    static func downsampleToScreen(data: Data) async -> PlatformImage? {
        #if os(macOS)
        let dimension: CGFloat = await MainActor.run {
            let frame = NSScreen.main?.frame
            return max(frame?.width ?? 1728, frame?.height ?? 1117)
        }
        #else
        let dimension: CGFloat = await MainActor.run {
            let bounds = UIScreen.main.bounds
            return max(bounds.width, bounds.height)
        }
        #endif
        return await downsample(data: data, maxDimension: dimension)
    }
}

/// Where an `AnimatedImage` load got to, read and written on the main actor only.
private final class MeshPhaseBox: @unchecked Sendable {
    var value: MeshMediaPhase = .loading
}

struct AnimatedImageHelper {
    /// Sniffs the GIF87a / GIF89a magic bytes for extensionless URLs (blossom hashes).
    static func isGIFData(_ data: Data) -> Bool {
        guard data.count >= 6 else { return false }
        let magic = data.prefix(6)
        return magic == Data("GIF87a".utf8) || magic == Data("GIF89a".utf8)
    }

    /// RIFF....WEBP container. Single-frame WebP decodes to one frame and
    /// shows still, so this is safe to route through the animated path.
    static func isWebPData(_ data: Data) -> Bool {
        data.count >= 12 && data.prefix(4) == Data("RIFF".utf8) && data[data.startIndex + 8 ..< data.startIndex + 12] == Data("WEBP".utf8)
    }
}

#if os(macOS)
struct AnimatedImage: NSViewRepresentable {
    let url: URL
    var contentMode: ContentMode = .fit
    var shouldAnimate: Bool = true
    var targetSize: CGSize? = nil
    /// Static image to show if `url` fetches successfully but decodes to
    /// nothing (e.g. a CDN variant that 200s with an empty body).
    var fallbackURL: URL? = nil
    var onLoad: ((CGSize) -> Void)? = nil
    /// Told when the photo is being looked up over FIPS, and how a failed
    /// load ended, for the caller's placeholder.
    var onPhase: ((MeshMediaPhase) -> Void)? = nil

    func makeNSView(context: Context) -> AspectFillImageView {
        let view = AspectFillImageView()
        view.contentMode = contentMode
        view.shouldAnimate = shouldAnimate
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        loadAsync(url: url, into: view, meshNote: context.environment.meshMediaNote)
        return view
    }

    func updateNSView(_ nsView: AspectFillImageView, context: Context) {
        nsView.contentMode = contentMode
        nsView.shouldAnimate = shouldAnimate
    }

    private func loadAsync(url: URL, into view: AspectFillImageView, meshNote: MeshMediaNote?) {
        // Check in-memory cache first for instant rendering. Skipped when animation
        // is requested: the cache may hold a static first-frame decode left behind
        // by a non-animating caller (e.g. a grid thumbnail) for the same URL.
        if self.shouldAnimate == false, let cached = MediaCacheService.shared.cachedImage(for: url) {
            view.image = cached
            onLoad?(cached.size)
            return
        }

        let phase = MeshPhaseBox()
        Task.detached(priority: .utility) {
            let data: Data?
            if let cached = MediaCacheService.shared.loadFromCache(url: url) {
                data = cached
            } else {
                // The note's own vault on the mesh when the URL fails.
                data = await MediaCacheService.shared.fetchData(
                    url: url, meshAuthor: meshNote?.author,
                    imetaSha256: meshNote?.imetaSha256[url.absoluteString],
                    onLookup: { phase.value = .meshLookup; self.onPhase?(.meshLookup) }
                )?.data
            }

            guard let data else {
                await MainActor.run {
                    self.onPhase?(.failed(after: phase.value, meshOnly: MediaCacheService.isMeshOnly(url)))
                }
                return
            }

            let image: PlatformImage?
            var animation: MacAnimatedFrames?
            // Animated WebP (nostr.build GIF previews) plays through the same
            // frame decoder, as on iOS.
            let isGIF = url.isGIF || AnimatedImageHelper.isGIFData(data) || AnimatedImageHelper.isWebPData(data)

            if isGIF {
                // Never NSImage(data:) + NSImageView.animates here: that keeps
                // the frames undecoded, and Core Animation then decodes the
                // next full-size frame on the main thread on every tick
                // (83-85 % of NV's busy main thread on a GIF screen, Mac perf
                // audit 12-12 #1). Frames are decoded here, off main, no
                // bigger than they draw.
                // Draw size: the caller's target, else the view's laid-out
                // bounds, else (not laid out yet) the screen.
                let (scale, screenSide, bounds) = await MainActor.run {
                    let screen = NSScreen.main
                    return (screen?.backingScaleFactor ?? 2.0,
                            max(screen?.frame.width ?? 1728, screen?.frame.height ?? 1117),
                            view.bounds.size)
                }
                let drawSize = self.targetSize ?? (bounds.width > 0 && bounds.height > 0 ? bounds : nil)
                if self.shouldAnimate {
                    animation = MacAnimatedFrames.decode(
                        data: data, drawSize: drawSize, fill: self.contentMode == .fill,
                        scale: scale, screenSide: screenSide)
                    image = animation.map { NSImage(cgImage: $0.poster, size: .zero) }
                } else {
                    let side = drawSize.map { max($0.width, $0.height) } ?? screenSide
                    image = await ImageDownsampler.downsample(data: data, maxDimension: side)
                }
            } else if let targetSize = self.targetSize {
                image = await ImageDownsampler.downsample(data: data, maxDimension: max(targetSize.width, targetSize.height))
            } else {
                // No explicit target: bound the decode to screen pixels instead
                // of materializing the full-resolution original.
                image = await ImageDownsampler.downsampleToScreen(data: data) ?? NSImage(data: data)
            }

            guard let image else {
                await self.loadFallback(into: view)
                return
            }

            // Cache static images and non-animated GIF thumbnails in memory
            if !isGIF || !self.shouldAnimate {
                await MainActor.run {
                    MediaCacheService.shared.cacheImage(image, for: url)
                }
            }

            let frames = animation
            await MainActor.run {
                view.setImage(image, animation: frames)
                self.onLoad?(image.size)
            }
        }
    }

    private func loadFallback(into view: AspectFillImageView) async {
        guard let fallbackURL else { return }
        guard let data = await MediaCacheService.shared.fetchData(url: fallbackURL) else { return }
        guard let image = NSImage(data: data) else { return }
        await MainActor.run {
            view.image = image
            self.onLoad?(image.size)
        }
    }
}

/// A GIF's frames, decoded and downsampled off the main thread, with each
/// frame's start time as a fraction of the loop.
struct MacAnimatedFrames: @unchecked Sendable {
    /// Each frame as an IOSurface, which Core Animation shares with the
    /// window server as is. A CGImage would be copied into CA's own memory,
    /// so every frame would be held twice.
    let frames: [AnyObject]
    /// The first frame, for sizing and for the still `image`.
    let poster: CGImage
    let keyTimes: [NSNumber]
    let duration: CFTimeInterval

    /// Most decoded bytes one playing GIF may hold. Over it, frames shrink
    /// first, down to `minSide` pixels, then every other frame is dropped
    /// (its time goes to the frame kept before it).
    static let byteBudget = 24 * 1024 * 1024
    static let maxFrames = 300
    private static let minSide = 160

    /// Single-frame data still decodes (one frame, shown still), so a GIF
    /// URL that's really a still image draws.
    /// `drawSize` is the view's size in points (nil: unknown, use the
    /// screen); `fill` scales the GIF to cover it rather than fit inside.
    nonisolated static func decode(data: Data, drawSize: CGSize?, fill: Bool,
                                   scale: CGFloat, screenSide: CGFloat) -> MacAnimatedFrames? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        // Pixel cap: no bigger than the view draws (never above the screen),
        // then smaller still if every frame at that size would pass the
        // byte budget.
        var side = max(1, Int(screenSide * scale))
        let props0 = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        if let w = props0?[kCGImagePropertyPixelWidth as String] as? Int,
           let h = props0?[kCGImagePropertyPixelHeight as String] as? Int, w > 0, h > 0 {
            let longest = max(w, h)
            if let drawSize, drawSize.width > 0, drawSize.height > 0 {
                let widthRatio = drawSize.width / CGFloat(w)
                let heightRatio = drawSize.height / CGFloat(h)
                let fitScale = fill ? max(widthRatio, heightRatio) : min(widthRatio, heightRatio)
                side = min(side, max(1, Int((CGFloat(longest) * fitScale * scale).rounded(.up))))
            }
            side = min(side, longest)
            let ratio = Double(side) / Double(longest)
            let frameBytes = Double(w) * ratio * Double(h) * ratio * 4
            let keptFrames = Double(min(count, maxFrames))
            if frameBytes * keptFrames > Double(byteBudget) {
                let shrink = (Double(byteBudget) / (frameBytes * keptFrames)).squareRoot()
                side = max(min(minSide, side), Int(Double(side) * shrink))
            }
        }

        // ShouldCacheImmediately decodes each frame here, in the caller's
        // background task, so Core Animation gets ready bitmaps.
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: kCFBooleanTrue,
            kCGImageSourceCreateThumbnailWithTransform: kCFBooleanTrue,
            kCGImageSourceShouldCacheImmediately: kCFBooleanTrue,
            kCGImageSourceThumbnailMaxPixelSize: side as NSNumber
        ] as CFDictionary

        var frames: [AnyObject] = []
        var poster: CGImage?
        var delays: [Double] = []
        var bytes = 0
        for i in 0..<count {
            let delay = frameDelay(source, i)
            // Over the frame or byte cap: hold the previous frame longer.
            if frames.count >= maxFrames || bytes >= byteBudget, !delays.isEmpty {
                delays[delays.count - 1] += delay
                continue
            }
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, i, options) else { continue }
            if poster == nil { poster = frame }
            if let surface = surface(from: frame) {
                frames.append(surface)
                bytes += IOSurfaceGetAllocSize(surface)
            } else {
                frames.append(frame)
                bytes += frame.bytesPerRow * frame.height
            }
            delays.append(delay)
        }
        guard let poster, !frames.isEmpty else { return nil }

        let total = delays.reduce(0, +)
        var keyTimes: [NSNumber] = []
        var elapsed = 0.0
        for delay in delays {
            keyTimes.append(NSNumber(value: elapsed / total))
            elapsed += delay
        }
        return MacAnimatedFrames(frames: frames, poster: poster, keyTimes: keyTimes, duration: total)
    }

    /// Draws a frame into a BGRA IOSurface. Nil if the surface can't be made;
    /// the caller then keeps the CGImage.
    nonisolated private static func surface(from image: CGImage) -> IOSurfaceRef? {
        let props: [CFString: Any] = [
            kIOSurfaceWidth: image.width,
            kIOSurfaceHeight: image.height,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfacePixelFormat: 0x42475241 // 'BGRA'
        ]
        guard let surface = IOSurfaceCreate(props as CFDictionary) else { return nil }
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        guard let context = CGContext(
            data: IOSurfaceGetBaseAddress(surface),
            width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: IOSurfaceGetBytesPerRow(surface),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return surface
    }

    nonisolated private static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let gif = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        let webp = props?[kCGImagePropertyWebPDictionary as String] as? [String: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double
            ?? gif?[kCGImagePropertyGIFDelayTime as String] as? Double
            ?? webp?[kCGImagePropertyWebPUnclampedDelayTime as String] as? Double
            ?? webp?[kCGImagePropertyWebPDelayTime as String] as? Double
            ?? 0.1
        // Browsers treat near-zero delays as 0.1 s; so does ImageIO's own player.
        return delay < 0.011 ? 0.1 : delay
    }
}

class AspectFillImageView: NSView {
    private var powerWatch: AnyCancellable?
    private let imageView = NSImageView()
    /// Plays a decoded GIF with a keyframe animation on `contents`, so the
    /// render server swaps ready bitmaps and the main thread does nothing
    /// per frame.
    private let frameLayer = CALayer()
    private var animation: MacAnimatedFrames?
    private static let animationKey = "gifFrames"

    var image: NSImage? {
        get { imageView.image }
        set { setImage(newValue, animation: nil) }
    }

    func setImage(_ image: NSImage?, animation: MacAnimatedFrames?) {
        imageView.image = image
        self.animation = animation.flatMap { $0.frames.count > 1 ? $0 : nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.contents = self.animation?.frames[0]
        frameLayer.isHidden = self.animation == nil
        imageView.isHidden = self.animation != nil
        CATransaction.commit()
        updatePlayback()
        needsLayout = true
    }

    var contentMode: ContentMode = .fit {
        didSet {
            needsLayout = true
        }
    }

    var shouldAnimate: Bool = true {
        didSet {
            if shouldAnimate != oldValue { updatePlayback() }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = true
        // GIFs no longer reach the image view as animated NSImages; this
        // guards any multi-frame NSImage set through `image` directly.
        imageView.animates = false
        imageView.imageScaling = .scaleAxesIndependently
        addSubview(imageView)
        frameLayer.contentsGravity = .resize
        frameLayer.isHidden = true
        layer?.addSublayer(frameLayer)
        // On the next turn, when `isOn` has its new value.
        powerWatch = PowerSaveMode.shared.$isOn.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePlayback() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePlayback()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        frameLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    /// Plays only while animating is wanted, the view is in a window and the
    /// device isn't saving power; a stopped GIF shows its first frame.
    private func updatePlayback() {
        frameLayer.removeAnimation(forKey: Self.animationKey)
        guard PowerSaveRule.playsGIF(wanted: shouldAnimate, saving: PowerSaveMode.shared.isOn),
              window != nil, let animation else { return }
        let keyframes = CAKeyframeAnimation(keyPath: "contents")
        keyframes.values = animation.frames
        keyframes.keyTimes = animation.keyTimes
        keyframes.calculationMode = .discrete
        keyframes.duration = animation.duration
        keyframes.repeatCount = .infinity
        keyframes.isRemovedOnCompletion = false
        // Media time, so every GIF starts at its own first frame.
        keyframes.beginTime = frameLayer.convertTime(CACurrentMediaTime(), from: nil)
        frameLayer.add(keyframes, forKey: Self.animationKey)
    }

    override func layout() {
        super.layout()

        guard let image = imageView.image else { return }
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return }

        let viewSize = bounds.size
        let widthRatio = viewSize.width / imageSize.width
        let heightRatio = viewSize.height / imageSize.height

        var scale: CGFloat

        switch contentMode {
        case .fill:
            scale = max(widthRatio, heightRatio)
        case .fit:
            scale = min(widthRatio, heightRatio)
        }

        let scaledWidth = imageSize.width * scale
        let scaledHeight = imageSize.height * scale

        let x = (viewSize.width - scaledWidth) / 2
        let y = (viewSize.height - scaledHeight) / 2

        let rect = NSRect(x: x, y: y, width: scaledWidth, height: scaledHeight)
        imageView.frame = rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.frame = rect
        CATransaction.commit()
    }
}
#else
struct AnimatedImage: UIViewRepresentable {
    let url: URL
    var contentMode: ContentMode = .fit
    var shouldAnimate: Bool = true
    var targetSize: CGSize? = nil
    /// Static image to show if `url` fetches successfully but decodes to
    /// nothing (e.g. a CDN variant that 200s with an empty body).
    var fallbackURL: URL? = nil
    var onLoad: ((CGSize) -> Void)? = nil
    /// Told when the photo is being looked up over FIPS, and how a failed
    /// load ended, for the caller's placeholder.
    var onPhase: ((MeshMediaPhase) -> Void)? = nil

    func makeUIView(context: Context) -> LoadCancellingImageView {
        let view = LoadCancellingImageView()
        view.contentMode = contentMode == .fill ? .scaleAspectFill : .scaleAspectFit
        view.clipsToBounds = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        let meshNote = context.environment.meshMediaNote
        // Off screen, an animated image's frames are dropped and any decode
        // still running is cancelled; back on screen it loads again.
        view.reload = { [weak view] in
            guard let view else { return }
            self.loadAsync(url: self.url, into: view, meshNote: meshNote)
        }
        loadAsync(url: url, into: view, meshNote: meshNote)
        return view
    }

    func updateUIView(_ uiView: LoadCancellingImageView, context: Context) {
        uiView.contentMode = contentMode == .fill ? .scaleAspectFill : .scaleAspectFit
    }

    static func dismantleUIView(_ uiView: LoadCancellingImageView, coordinator: ()) {
        uiView.cancelLoad()
        uiView.reload = nil
        uiView.image = nil
    }

    private func loadAsync(url: URL, into view: LoadCancellingImageView, meshNote: MeshMediaNote?) {
        // Check in-memory cache first for instant rendering. Skipped when animation
        // is requested: the cache may hold a static first-frame decode left behind
        // by a non-animating caller (e.g. a grid thumbnail) for the same URL.
        let plays = view.playsNow(wanted: shouldAnimate)
        if self.shouldAnimate == false, let cached = MediaCacheService.shared.cachedImage(for: url) {
            view.image = cached
            onLoad?(cached.size)
            return
        }
        // A GIF played a moment ago (scrolled away and back): its kept frames.
        let gifPixels = plays ? Self.gifPixelSize(targetSize) : 0
        let gifKey = AnimatedGIFCache.key(url, maxPixelSize: gifPixels)
        if plays, let kept = AnimatedGIFCache.shared.image(for: gifKey) {
            view.cancelLoad()
            view.show(kept)
            onLoad?(kept.size)
            return
        }

        let phase = MeshPhaseBox()
        view.cancelLoad()
        view.loadTask = Task.detached(priority: .utility) {
            let data: Data?
            if let cached = MediaCacheService.shared.loadFromCache(url: url) {
                data = cached
            } else {
                // The note's own vault on the mesh when the URL fails.
                data = await MediaCacheService.shared.fetchData(
                    url: url, meshAuthor: meshNote?.author,
                    imetaSha256: meshNote?.imetaSha256[url.absoluteString],
                    onLookup: { phase.value = .meshLookup; self.onPhase?(.meshLookup) }
                )?.data
            }

            if Task.isCancelled { return }
            guard let data else {
                await MainActor.run {
                    self.onPhase?(.failed(after: phase.value, meshOnly: MediaCacheService.isMeshOnly(url)))
                }
                return
            }

            let image: UIImage?
            // Animated WebP (nostr.build GIF previews) plays through the same
            // frame decoder; UIImage(data:) would show only its first frame.
            let isGIF = url.isGIF || AnimatedImageHelper.isGIFData(data) || AnimatedImageHelper.isWebPData(data)

            if isGIF {
                if plays {
                    image = Self.makeAnimatedGIF(data: data, maxPixelSize: gifPixels)
                } else {
                    image = UIImage(data: data)
                }
            } else if let targetSize = self.targetSize {
                image = await ImageDownsampler.downsample(data: data, maxDimension: max(targetSize.width, targetSize.height))
            } else {
                // No explicit target: bound the decode to screen pixels instead
                // of materializing the full-resolution original.
                image = await ImageDownsampler.downsampleToScreen(data: data) ?? UIImage(data: data)
            }

            if Task.isCancelled { return }
            guard let image else {
                await self.loadFallback(into: view)
                return
            }

            // Cache static images and non-animated GIF thumbnails in memory
            if !isGIF || !plays {
                await MainActor.run {
                    MediaCacheService.shared.cacheImage(image, for: url)
                }
            }

            await MainActor.run {
                guard !Task.isCancelled else { return }
                if isGIF, plays, (image.images?.count ?? 0) > 1 {
                    AnimatedGIFCache.shared.store(image, for: gifKey)
                }
                view.show(image)
                self.onLoad?(image.size)
            }
        }
    }

    /// A GIF's frame size: a target size bounds every frame's decode, so a
    /// small animated thumbnail doesn't hold full-size frames. No target: cap
    /// at the screen's longest side, never above what the screen can show.
    private static func gifPixelSize(_ targetSize: CGSize?) -> Int {
        let screen = UIScreen.main
        return targetSize.map { Int(max($0.width, $0.height) * screen.scale) }
            ?? Int(max(screen.nativeBounds.width, screen.nativeBounds.height))
    }

    private func loadFallback(into view: UIImageView) async {
        guard let fallbackURL else { return }
        guard let data = await MediaCacheService.shared.fetchData(url: fallbackURL) else { return }
        guard let image = UIImage(data: data) else { return }
        await MainActor.run {
            view.image = image
            self.onLoad?(image.size)
        }
    }

    /// Decodes all GIF frames via CGImageSource and returns an animating UIImage.
    /// UIImage(data:) only decodes the first frame, so looping requires this.
    /// Same memory budget as the Mac (`MacAnimatedFrames`): at most
    /// `byteBudget` decoded bytes and `maxFrames` frames per GIF. Over it,
    /// frames shrink first (down to `minSide`), then the GIF stops at the
    /// last frame that fits and loops from there (`UIImage.animatedImage`
    /// spreads its time evenly over the frames it has, so counting the
    /// dropped frames' time would play the kept ones slowed). Without it a 1080 px,
    /// 200-frame GIF held ~930 MB and scrolling past a few was a jetsam.
    static let byteBudget = 24 * 1024 * 1024
    static let maxFrames = 300
    private static let minSide = 160

    nonisolated private static func makeAnimatedGIF(data: Data, maxPixelSize: Int? = nil) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return UIImage(data: data) }

        var side = maxPixelSize ?? Int.max
        let props0 = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        if let w = props0?[kCGImagePropertyPixelWidth as String] as? Int,
           let h = props0?[kCGImagePropertyPixelHeight as String] as? Int, w > 0, h > 0 {
            let longest = max(w, h)
            side = max(1, min(side, longest))
            let ratio = Double(side) / Double(longest)
            let frameBytes = Double(w) * ratio * Double(h) * ratio * 4
            let keptFrames = Double(min(count, maxFrames))
            if frameBytes * keptFrames > Double(byteBudget) {
                let shrink = (Double(byteBudget) / (frameBytes * keptFrames)).squareRoot()
                side = max(min(minSide, side), Int(Double(side) * shrink))
            }
        } else if side == Int.max {
            // Unknown size and no cap from the caller: a conservative side.
            side = 1024
        }

        // ShouldCacheImmediately decodes each frame here, in the caller's
        // background task. Without it the frames stay undecoded and Core
        // Animation decodes all of them on the main thread at the layer's
        // first commit: 36-95 ms per GIF while the feed coasts (Tom, coast
        // hitch 11-26 #2).
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: kCFBooleanTrue,
            kCGImageSourceCreateThumbnailWithTransform: kCFBooleanTrue,
            kCGImageSourceShouldCacheImmediately: kCFBooleanTrue,
            kCGImageSourceThumbnailMaxPixelSize: side as NSNumber
        ] as CFDictionary

        var frames: [UIImage] = []
        var totalDuration: Double = 0
        var bytes = 0

        for i in 0..<count {
            // The row scrolled away: stop decoding.
            if Task.isCancelled { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]
            let gifDict = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let webpDict = props?[kCGImagePropertyWebPDictionary as String] as? [String: Any]
            let delay = gifDict?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double
                     ?? gifDict?[kCGImagePropertyGIFDelayTime as String] as? Double
                     ?? webpDict?[kCGImagePropertyWebPUnclampedDelayTime as String] as? Double
                     ?? webpDict?[kCGImagePropertyWebPDelayTime as String] as? Double
                     ?? 0.1
            // Over the frame or byte cap: the loop ends here, at normal speed.
            if frames.count >= maxFrames || bytes >= byteBudget, !frames.isEmpty {
                break
            }
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, i, options) else { continue }
            frames.append(UIImage(cgImage: cgImage))
            bytes += cgImage.bytesPerRow * cgImage.height
            totalDuration += max(delay, 0.011)
        }

        guard !frames.isEmpty else { return nil }
        return UIImage.animatedImage(with: frames, duration: totalDuration)
    }

}
#endif

// URL media type helpers are now in SupportedMediaFormats.swift

