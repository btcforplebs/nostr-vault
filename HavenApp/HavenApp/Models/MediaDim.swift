import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// A photo's or video's width x height as a chat message names it: the
/// NIP-92 imeta `dim` of a group message (GroupMediaSender) and the `dim` tag
/// of a NIP-17 kind 15 file (DMMediaSender), so other clients draw it at its
/// shape before it loads. A video's is its track's natural size after the
/// track's rotation, so a portrait phone clip says portrait.
enum MediaDim {
    /// `"WxH"`, nil when either side is unknown or not positive.
    static func string(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width)x\(height)"
    }

    static func string(_ size: (width: Int, height: Int)?) -> String? {
        string(width: size?.width, height: size?.height)
    }

    /// The size a track with `natural` size shows at once `transform` (its
    /// preferredTransform) is applied, rounded; nil when empty.
    static func oriented(_ natural: CGSize, _ transform: CGAffineTransform) -> (width: Int, height: Int)? {
        let shown = natural.applying(transform)
        let width = Int(abs(shown.width).rounded()), height = Int(abs(shown.height).rounded())
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// A photo's pixel size from its header (no full decode).
    static func ofImage(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        return (width, height)
    }

    /// A video file's shown size: its first video track, rotated; nil when it has none.
    static func ofVideo(at url: URL) async -> (width: Int, height: Int)? {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform)
        else { return nil }
        return oriented(natural, transform)
    }
}
