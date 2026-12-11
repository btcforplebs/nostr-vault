import AVFoundation
import Foundation

/// A full-screen clip handed to the mini player (Minimize): the asset the
/// viewer was playing — a cached or mesh-rescued file — the MIME type it was
/// opened as, and where to pick it up.
struct VideoHandOff {
    let trackID: String
    /// Used for the first load only: an asset keeps a load failure, so a
    /// reload opens the file again (`mimeOverride`).
    var asset: AVAsset?
    let mimeOverride: String?
    /// Seconds in; cleared once used or once the item fails, so a reload
    /// starts from the bar's own time rather than the tap's.
    var start: Double?
}

extension PlayerTrack {
    /// Live and clips: the bar's player is also shown as video (the round
    /// artwork, and the window it reopens), whose own controls play and pause it.
    var sharesPlayer: Bool { isLive || isVideo }
    /// No repeat and no next: a stream has no end, and a clip plays once.
    var playsOnce: Bool { isLive || isVideo }
}

extension MusicPlayerService {
    /// The player behind a minimized clip, for the viewer it reopens: the
    /// same player, so the sound plays straight through and the viewer
    /// opens at the bar's time.
    var videoPlayer: AVPlayer? { current?.isVideo == true ? visiblePlayer : nil }

    /// Minimize on a full-screen clip: its sound carries on in the mini
    /// player from `start`, and plays once. Replaces whatever was queued,
    /// as a minimized live stream does.
    /// Never a decrypted DM file: the bar outlives Delete Account, Clear
    /// Cache and account switches, which remove those copies.
    func playVideo(asset: AVAsset, url: URL, mimeOverride: String?, at start: Double, duration: Double?,
                   title: String, artist: String, artworkURL: URL?) {
        guard !DMFileTransfer.isOpenedFile(url) else { return }
        let id = "video:\(url.absoluteString)"
        videoHandOff = VideoHandOff(trackID: id, asset: asset, mimeOverride: mimeOverride,
                                    start: start.isFinite ? max(0, start) : nil)
        play(tracks: [PlayerTrack(
            id: id, title: title, artist: artist, artworkURL: artworkURL, audioURL: url,
            duration: duration.flatMap { $0.isFinite && $0 > 0 ? Int($0) : nil }, isVideo: true
        )], startAt: 0)
    }

    /// The viewer's own asset in a new item, so a local or mesh file and its
    /// MIME type carry over and nothing downloads again. Later loads (resume
    /// after a failure) open the URL fresh with the same MIME type.
    func handedOverItem(for track: PlayerTrack, url: URL) -> AVPlayerItem? {
        guard track.isVideo, let handOff = videoHandOff, handOff.trackID == track.id else { return nil }
        if let asset = handOff.asset {
            videoHandOff?.asset = nil
            return AVPlayerItem(asset: asset)
        }
        let options = handOff.mimeOverride.map { [AVURLAssetOverrideMIMETypeKey: $0] } ?? [:]
        return AVPlayerItem(asset: AVURLAsset(url: url, options: options))
    }

    /// The handed-over clip failed before its first seek: a reload starts
    /// from the bar's time, not back at the tap's.
    func dropHandOffStart(for track: PlayerTrack) {
        guard track.isVideo, videoHandOff?.trackID == track.id else { return }
        videoHandOff?.start = nil
    }

    /// Where the handed-over clip starts, once: a reload after a failure
    /// starts over rather than jumping back to the tap's time.
    func takeHandOffStart(for track: PlayerTrack) -> Double? {
        guard track.isVideo, let handOff = videoHandOff, handOff.trackID == track.id,
              let start = handOff.start else { return nil }
        videoHandOff?.start = nil
        return start > 0.5 ? start : nil
    }

    /// A clip waiting for its first seek: it starts playing once that lands,
    /// so the sound never blips from 0:00 first.
    func waitsForHandOffSeek(_ track: PlayerTrack) -> Bool {
        guard track.isVideo, let handOff = videoHandOff, handOff.trackID == track.id,
              let start = handOff.start else { return false }
        return start > 0.5
    }
}

/// A live stream's video copy, buffering on a muted player of its own while
/// the mini player's sound-only item plays on; handed over once it can play
/// without a gap, so reopening a minimized stream never stops its sound
/// (Logen 2026-12-11). One at a time.
@MainActor
final class LivePreparedVideo {
    private var player: AVPlayer?
    private var item: AVPlayerItem?
    private var observations: [NSKeyValueObservation] = []
    private var timeout: Task<Void, Never>?
    private var onReady: ((AVPlayerItem) -> Void)?

    var isPreparing: Bool { item != nil }

    func prepare(_ item: AVPlayerItem, onReady: @escaping (AVPlayerItem) -> Void) {
        drop()
        let side = AVPlayer(playerItem: item)
        side.isMuted = true
        player = side
        self.item = item
        self.onReady = onReady
        let check: (AVPlayerItem) -> Void = { [weak self] item in
            Task { @MainActor in self?.changed(item) }
        }
        observations = [
            item.observe(\.status, options: [.new]) { item, _ in check(item) },
            item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { item, _ in check(item) },
        ]
        // A copy that never gets ready goes in anyway: the window wants its
        // video, and that is the old reload, no worse.
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self, self.item === item else { return }
            self.handOver()
        }
    }

    /// Lets go of a copy still buffering.
    func drop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        clear()
    }

    private func changed(_ item: AVPlayerItem) {
        guard self.item === item else { return }
        if item.status == .failed {
            // The sound plays on; the next Play loads the stream fresh.
            drop()
        } else if item.status == .readyToPlay, item.isPlaybackLikelyToKeepUp {
            handOver()
        }
    }

    private func handOver() {
        guard let item, let onReady else { return }
        // An item plays on one player at a time: off the side one first.
        player?.replaceCurrentItem(with: nil)
        clear()
        onReady(item)
    }

    private func clear() {
        player = nil
        item = nil
        onReady = nil
        observations = []
        timeout?.cancel()
        timeout = nil
    }
}
