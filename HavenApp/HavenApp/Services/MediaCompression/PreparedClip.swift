import AVFoundation

/// The video export a DM video goes through before it is locked
/// (DMVideoAttachment.compressed): H.264 MP4 at up to 1080p, laid out for
/// streaming. It was the diVine composer's; the composer is gone.
enum PreparedClip {
    enum PrepareError: LocalizedError {
        case noVideoTrack, exportFailed(String)
        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return "That file has no video in it."
            case .exportFailed(let why): return "Couldn't convert the video: \(why)"
            }
        }
    }

    /// `forSharing` drops location and other identifying metadata as it copies.
    static func export(_ asset: AVAsset, to output: URL, timeRange: CMTimeRange? = nil, forSharing: Bool = false) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1920x1080) else {
            throw PrepareError.exportFailed("no exporter")
        }
        session.shouldOptimizeForNetworkUse = true
        if let timeRange { session.timeRange = timeRange }
        if forSharing { session.metadataItemFilter = .forSharing() }
        if #available(iOS 18, macOS 15, *) {
            do {
                try await session.export(to: output, as: .mp4)
            } catch {
                throw PrepareError.exportFailed(error.localizedDescription)
            }
        } else {
            session.outputURL = output
            session.outputFileType = .mp4
            await withCheckedContinuation { continuation in
                session.exportAsynchronously { continuation.resume() }
            }
            guard session.status == .completed else {
                throw PrepareError.exportFailed(session.error?.localizedDescription ?? "unknown error")
            }
        }
    }
}
