import AVFoundation

extension LiveQuality {
    /// Sets the caps on the playing item, leaving the item itself alone.
    /// The lowest video variant needs the stream's ladder: read from the
    /// asset (already loaded for playback), then applied if the item still
    /// wants it.
    @MainActor
    func apply(to item: AVPlayerItem) {
        set(caps(), on: item)
        guard self == .lowestVideo, let asset = item.asset as? AVURLAsset else { return }
        Task { @MainActor in
            guard let variants = try? await asset.load(.variants) else { return }
            let peak = variants.filter { $0.videoAttributes != nil }.compactMap(\.peakBitRate).min()
            // Moved on meanwhile (shown, or the app went away): leave it.
            guard item.preferredMaximumResolution == CGSize(width: 1, height: 1),
                  item.preferredPeakBitRate == 0 else { return }
            set(caps(lowestVideoPeak: peak), on: item)
        }
    }

    private func set(_ caps: (peakBitRate: Double, maxResolution: CGSize), on item: AVPlayerItem) {
        if item.preferredPeakBitRate != caps.peakBitRate { item.preferredPeakBitRate = caps.peakBitRate }
        if item.preferredMaximumResolution != caps.maxResolution { item.preferredMaximumResolution = caps.maxResolution }
    }
}
