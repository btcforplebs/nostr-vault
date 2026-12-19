import SwiftUI

/// The picture with its captions, drawn at `size`. With `editing` off it is
/// exactly what the PNG shows (`MemeRenderer` draws it at full size).
struct MemeCanvas: View {
    let image: CGImage
    let boxes: [MemeTextBox]
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
            ForEach(boxes) { box in
                if !box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    MemeCaptionText(text: box.text,
                                    fontSize: box.fontSize * size.width,
                                    width: box.width * size.width)
                        .position(x: box.center.x * size.width, y: box.center.y * size.height)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

/// Turns a finished meme into PNG bytes at the picture's own size.
enum MemeRenderer {
    /// Longest side of the PNG. Imgflip templates are smaller than this; a GIF
    /// still or a big photo is scaled down to keep the upload light.
    static let maxSide: CGFloat = 1600

    @MainActor
    static func png(image: CGImage, boxes: [MemeTextBox]) -> Data? {
        let natural = CGSize(width: image.width, height: image.height)
        let shrink = min(1, maxSide / max(natural.width, natural.height))
        let size = CGSize(width: (natural.width * shrink).rounded(), height: (natural.height * shrink).rounded())
        let renderer = ImageRenderer(content: MemeCanvas(image: image, boxes: boxes, size: size)
            .environment(\.colorScheme, .light))
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(size)
        guard let cgImage = renderer.cgImage else { return nil }
        return pngData(cgImage)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Downloads a template or GIF and decodes its first frame, no bigger
    /// than `maxSide`. A GIF gives its still first frame: text on a moving
    /// GIF is not offered.
    static func loadFirstFrame(from url: URL) async throws -> CGImage {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LoadError.unavailable
        }
        guard data.count <= 25 * 1024 * 1024 else { throw LoadError.unavailable }
        return try decodeFirstFrame(data)
    }

    static func decodeFirstFrame(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw LoadError.notAnImage }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw LoadError.notAnImage
        }
        return image
    }

    enum LoadError: LocalizedError {
        case unavailable, notAnImage
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Couldn't download that picture. Try again or pick another."
            case .notAnImage: return "That picture couldn't be opened. Pick another."
            }
        }
    }
}
