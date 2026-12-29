import AVFoundation
import Foundation

/// A live item's quality for where it shows (`LiveQuality`), and how a live
/// item is made. Moved out of MusicPlayerService.swift, which was near 800
/// lines.
extension MusicPlayerService {
    /// The current live item's caps for where it shows now.
    func applyLiveQuality(lowData: Bool = LowDataNow.isOn) {
        guard current?.isLive == true, let item = player.currentItem else { return }
        liveQuality(lowData: lowData).apply(to: item) { [weak self] in
            self?.player.currentItem === item && self?.liveQuality() == .lowestVideo
        }
    }

    func liveQuality(lowData: Bool = LowDataNow.isOn) -> LiveQuality {
        LiveQuality.plan(shown: liveShowsVideo, background: inBackground, lowData: lowData)
    }

    /// A live HLS stream plays through `HLSLowLatencyStripper`: zap.stream's
    /// low-latency playlists fail outright in AVPlayer, and plain live HLS
    /// plays everywhere, a couple of seconds further behind.
    ///
    /// A stream's HLS variants carry its video, and AVPlayer picks the best
    /// one the network allows, kept running by the audio background mode.
    /// The master keeps every variant, so the same item can show video again
    /// at any time; `LiveQuality` caps it for where it shows.
    func makeItem(url: URL, isLive: Bool) -> AVPlayerItem {
        if url.scheme == LockedAudio.scheme, let item = LockedAudio.shared.item(for: url) { return item }
        let item: AVPlayerItem
        if isLive, url.pathExtension.lowercased() == "m3u8", let wrapped = HLSLowLatencyStripper.wrap(url) {
            let asset = AVURLAsset(url: wrapped)
            asset.resourceLoader.setDelegate(HLSLowLatencyStripper.shared, queue: HLSLowLatencyStripper.shared.queue)
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        if isLive {
            liveQuality().apply(to: item) { [weak self] in
                self?.player.currentItem === item && self?.liveQuality() == .lowestVideo
            }
        }
        return item
    }
}
