import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A finished meme, ready to upload: a PNG for a still picture, an animated
/// GIF for a GIF.
struct MemeExport {
    let data: Data
    let type: UTType
}

extension MemeAnimation: @unchecked Sendable {}

/// Writes an animated meme as a GIF: the GIF's own frames and timing, with
/// each caption drawn on the frames inside its show-from/show-to range.
/// Captions are rendered once each (SwiftUI, so they match the editor
/// exactly) and then laid on the frames with Core Graphics off the main
/// thread.
enum MemeGIFRenderer {
    /// Upload cap. Most media servers take far more, but a feed has to
    /// download the whole GIF before it plays.
    static let maxBytes = 8 * 1024 * 1024

    /// Tried in order until one fits `maxBytes`: narrower first, then every
    /// second or third frame (each kept frame holds the dropped ones' time,
    /// so the GIF still runs at its own speed).
    static let attempts: [(width: CGFloat, stride: Int)] = [
        (480, 1), (400, 1), (320, 1), (320, 2), (240, 2), (240, 3),
    ]

    enum ExportError: LocalizedError {
        case tooLarge, failed, cancelled
        var errorDescription: String? {
            switch self {
            case .cancelled: return nil
            case .tooLarge: return "This GIF is too long to fit 8 MB with text on it. Pick a shorter one."
            case .failed: return "Couldn't make the GIF. Try again."
            }
        }
    }

    /// One caption drawn on a clear canvas the size of the GIF, with when
    /// it shows.
    struct Layer: @unchecked Sendable {
        let image: CGImage
        let box: MemeTextBox
    }

    @MainActor
    static func layers(for boxes: [MemeTextBox], size: CGSize) -> [Layer] {
        boxes.compactMap { box in
            guard !box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let renderer = ImageRenderer(content: MemeCanvasCaptions(boxes: [box], size: size)
                .environment(\.colorScheme, .light))
            renderer.scale = 1
            renderer.isOpaque = false
            renderer.proposedSize = ProposedViewSize(size)
            return renderer.cgImage.map { Layer(image: $0, box: box) }
        }
    }

    /// The finished GIF, or why there isn't one. Runs off the main thread;
    /// cancelling the calling task (the editor closing) stops it between
    /// frames.
    @MainActor
    static func gif(animation: MemeAnimation, boxes: [MemeTextBox]) async -> Result<Data, ExportError> {
        let layers = layers(for: boxes, size: animation.size)
        let work = Task.detached(priority: .userInitiated) { () -> Result<Data, ExportError> in
            var tried: [(CGFloat, Int)] = []
            for attempt in attempts {
                // `decode` already sized the frames to the memory budget,
                // so no attempt is bigger than the frames themselves.
                let width = min(attempt.width, animation.size.width)
                if tried.contains(where: { $0 == (width, attempt.stride) }) { continue }
                tried.append((width, attempt.stride))
                guard let data = encode(animation, layers: layers, width: width, stride: attempt.stride) else {
                    return .failure(Task.isCancelled ? .cancelled : .failed)
                }
                if data.count <= maxBytes { return .success(data) }
            }
            return .failure(.tooLarge)
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    static func encode(_ animation: MemeAnimation, layers: [Layer], width: CGFloat, stride: Int) -> Data? {
        let scale = width / max(1, animation.size.width)
        let size = CGSize(width: width.rounded(), height: (animation.size.height * scale).rounded())
        let kept = Array(Swift.stride(from: 0, to: animation.frames.count, by: max(1, stride)))
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let rect = CGRect(origin: .zero, size: size)

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString,
                                                                 kept.count, nil) else { return nil }
        let fileProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
        CGImageDestinationSetProperties(destination, fileProps as CFDictionary)

        for index in kept {
            if Task.isCancelled { return nil }
            // The whole time this kept frame stands for, dropped frames included.
            let span = animation.span(ofFrame: index, stride: stride)
            context.clear(rect)
            context.draw(animation.frames[index], in: rect)
            for layer in layers where layer.box.isShown(during: span) {
                context.draw(layer.image, in: rect)
            }
            guard let frame = context.makeImage() else { return nil }
            let covered = index..<min(animation.frames.count, index + max(1, stride))
            let delay = covered.reduce(0) { $0 + animation.delays[$1] }
            let frameProps = [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ]]
            CGImageDestinationAddImage(destination, frame, frameProps as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// Just the captions, on a clear canvas: one GIF caption layer.
struct MemeCanvasCaptions: View {
    let boxes: [MemeTextBox]
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: size.width, height: size.height)
            ForEach(boxes) { box in
                MemeCaptionText(text: box.text,
                                fontSize: box.fontSize * size.width,
                                width: box.width * size.width)
                    .position(x: box.center.x * size.width, y: box.center.y * size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}
