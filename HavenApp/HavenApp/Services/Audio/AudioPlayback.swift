import AVFoundation
import Foundation
import MediaPlayer

/// Remembers where each episode was left (Audio plan B2), in the app's
/// defaults. Held in memory every tick, written at most every 10 s and on
/// pause or stop, so a long episode doesn't write twice a second.
@MainActor
final class AudioResumeStore {
    static let shared = AudioResumeStore()
    private static let key = "audioResumePositions"
    private static let writeEvery: TimeInterval = 10

    private var positions: AudioResumePositions
    private var dirty = false
    private var lastWrite = Date.distantPast
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        positions = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(AudioResumePositions.self, from: $0) } ?? AudioResumePositions()
    }

    /// Where `track` starts: its own `resumeAt` first, then the saved place.
    func start(for track: PlayerTrack) -> Double? {
        if let at = track.resumeAt, at > 0.5 { return at }
        guard track.source?.remembersPosition == true else { return nil }
        return positions.position(for: track.id)
    }

    func note(_ track: PlayerTrack, seconds: Double, duration: Double, flush: Bool = false) {
        guard track.source?.remembersPosition == true else { return }
        if positions.record(id: track.id, seconds: seconds, duration: duration) { dirty = true }
        if flush || Date().timeIntervalSince(lastWrite) >= Self.writeEvery { write() }
    }

    func finish(_ track: PlayerTrack) {
        guard track.source?.remembersPosition == true, positions.finish(id: track.id) else { return }
        dirty = true
        write()
    }

    /// Factory Reset: a song or episode is kept by its author, who can be one of your accounts.
    func forgetForReset() {
        positions = AudioResumePositions()
        dirty = false
        defaults.removeObject(forKey: Self.key)
    }

    private func write() {
        lastWrite = Date()
        guard dirty, let data = try? JSONEncoder().encode(positions) else { return }
        defaults.set(data, forKey: Self.key)
        dirty = false
    }
}

extension PlayerTrack {
    /// Back 15 / forward 30 instead of previous / next.
    var skipsBySeconds: Bool { source?.skipsBySeconds == true }
    var allowsSpeed: Bool { source?.allowsSpeed == true }
}

extension MusicPlayerService {
    /// Back or forward `seconds` within the item, never past either end.
    func skip(by seconds: Double) {
        guard let track = current, !track.isLive else { return }
        let target = VideoPlayerControls.skipTarget(current: elapsed, by: seconds,
                                                    duration: duration > 0 ? duration : nil)
        seek(to: target)
    }

    /// 1× → 1.25× → 1.5× → 1.75× → 2× → 1×, for episodes and web pages.
    func cycleSpeed() {
        guard current?.allowsSpeed == true else { return }
        setSpeed(AudioPlaybackRules.nextSpeed(after: rate))
    }

    /// The lock screen's skip and speed commands. Like the others, they
    /// stand aside while a full-screen clip holds the lock screen.
    func configureAudioCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.addTarget { [weak self] _ in
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            Task { @MainActor in self?.skip(by: -AudioPlaybackRules.skipBackSeconds) }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            Task { @MainActor in self?.skip(by: AudioPlaybackRules.skipForwardSeconds) }
            return .success
        }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard !VideoNowPlaying.isActive,
                  let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            Task { @MainActor in
                guard self?.current?.allowsSpeed == true else { return }
                self?.setSpeed(AudioPlaybackRules.clampedSpeed(event.playbackRate))
            }
            return .success
        }
    }

    /// Skip and speed for the item as it is now. VideoNowPlaying sets its
    /// own 10 s skips while it holds the lock screen, so the intervals are
    /// set again each time.
    func refreshAudioCommandStates() {
        let center = MPRemoteCommandCenter.shared()
        // Live (a web radio page) has no seconds to skip.
        let skips = current?.skipsBySeconds == true && current?.isLive != true
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: AudioPlaybackRules.skipBackSeconds)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: AudioPlaybackRules.skipForwardSeconds)]
        center.skipBackwardCommand.isEnabled = skips
        center.skipForwardCommand.isEnabled = skips
        center.changePlaybackRateCommand.supportedPlaybackRates = AudioPlaybackRules.speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.isEnabled = current?.allowsSpeed == true
    }
}
