import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A profile picture that must go out as picked: turning an animated or
/// see-through one into a JPEG leaves a still on a flat background.
/// Everything else is still sent as a smaller JPEG by the screens that pick it.
enum ProfilePicture {
    /// `data` as it should be uploaded when it moves or has see-through
    /// parts; nil when it is an ordinary picture (or none at all).
    /// The bytes stay the same when other apps can draw them. A see-through
    /// picture they can't (HEIC, TIFF) becomes a PNG of up to `maxPixel`.
    static func keptAsPicked(_ data: Data, maxPixel: Int = 1024) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }) else { return nil }
        let drawnEverywhere = [UTType.gif, .png, .webP].contains(type)
        if drawnEverywhere, CGImageSourceGetCount(source) > 1 { return data }
        guard let image = seeThrough(source, maxPixel: maxPixel) else { return nil }
        return drawnEverywhere ? data : png(image)
    }

    /// What the upload is announced as.
    static func mimeType(of data: Data) -> String {
        CGImageSourceCreateWithData(data as CFData, nil)
            .flatMap { CGImageSourceGetType($0) as String? }
            .flatMap { UTType($0)?.preferredMIMEType } ?? "image/jpeg"
    }

    /// The first frame, when some of it can be seen through. Screenshots carry
    /// an alpha channel with nothing see-through in it, so the pixels decide.
    private static func seeThrough(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard properties?[kCGImagePropertyHasAlpha] as? Bool == true,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn && alpha.contains { $0 < 250 } ? image : nil
    }

    private static func png(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
