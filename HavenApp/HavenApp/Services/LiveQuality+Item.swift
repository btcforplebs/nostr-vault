import AVFoundation

extension LiveQuality {
    /// Sets the caps on the playing item, leaving the item itself alone.
    /// The lowest video variant needs the stream's ladder, read from the
    /// asset (already loaded for playback); applied if `stillWanted` says
    /// the item still wants it. A ladder that can't be read, or has no
    /// video, gets the sound alone, never the top variant (Tron #3826).
    @MainActor
    func apply(to item: AVPlayerItem, stillWanted: @escaping @MainActor () -> Bool = { false }) {
        set(caps(), on: item)
        guard self == .lowestVideo, let asset = item.asset as? AVURLAsset else { return }
        Task { @MainActor in
            let variants = try? await asset.load(.variants)
            let peak = variants?.filter({ $0.videoAttributes != nil }).compactMap(\.peakBitRate).min()
            guard stillWanted() else { return }
            if let peak, peak > 0 {
                set(caps(lowestVideoPeak: peak), on: item)
            } else {
                set(Self.unreadableLadder.caps(), on: item)
            }
        }
    }

    /// The caps alone, for a player off the main actor's books (the stream
    /// window's own, `VideoPlaybackService`).
    func set(on item: AVPlayerItem) { set(caps(), on: item) }

    private func set(_ caps: (peakBitRate: Double, maxResolution: CGSize), on item: AVPlayerItem) {
        if item.preferredPeakBitRate != caps.peakBitRate { item.preferredPeakBitRate = caps.peakBitRate }
        if item.preferredMaximumResolution != caps.maxResolution { item.preferredMaximumResolution = caps.maxResolution }
    }
}
