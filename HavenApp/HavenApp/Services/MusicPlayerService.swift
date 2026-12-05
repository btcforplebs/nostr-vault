import AVFoundation
import Combine
import Foundation
import MediaPlayer
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Something the app-wide player can play: a Wavlake song, the sound of
/// a live stream (so a stream keeps going in the mini player and on the
/// lock screen while you browse), or a minimized video clip.
struct PlayerTrack: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkURL: URL?
    let audioURL: URL?
    let duration: Int?
    var isLive = false
    /// A full-screen clip minimized into the bar: plays once, can be
    /// scrubbed, and reopens as video (MusicPlayerService+Video).
    var isVideo = false
    var albumTitle: String? = nil
    var pageURL: URL? = nil
    /// The song behind this item, for Share and the artist's profile.
    var wavlake: WavlakeTrack? = nil
    /// A live stream's host, for opening their profile.
    var hostPubkey: String? = nil
    /// Where it comes from (Audio plan B2); nil for live and clips.
    var source: AudioSource? = nil
    /// Its speed, used where the source allows one (episodes, web pages).
    var rate: Float = 1
    /// Where to start, ahead of any remembered place (AudioResumeStore).
    var resumeAt: Double? = nil
    /// An episode's show, so the player can zap its podcaster (PlayerPodcast).
    var podcast: PlayerPodcast? = nil
}

extension PlayerTrack {
    init(_ track: WavlakeTrack) {
        self.init(id: track.id, title: track.title, artist: track.artist,
                  artworkURL: track.artworkURL, audioURL: track.audioURL, duration: track.duration,
                  albumTitle: track.albumTitle, pageURL: track.pageURL, wavlake: track, source: .wavlake)
    }
}

/// Plays Wavlake tracks and live-stream audio app-wide: keeps going while you browse, switch tabs
/// or lock the phone, and shows on the lock screen / Control Center (and
/// the Mac's Now Playing) with play, pause, next, previous and scrubbing.
@MainActor
final class MusicPlayerService: ObservableObject {
    static let shared = MusicPlayerService()

    @Published private(set) var queue: [PlayerTrack] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var isPlaying = false {
        // Video surfaces must not take the session from under this player.
        didSet {
            AudioSessionManager.shared.appAudioIsPlaying = isPlaying
            interruption.setPlaying(isPlaying)
        }
    }
    @Published private(set) var isBuffering = false
    /// Seconds into the current track, refreshed twice a second while playing.
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    /// The current item's speed: 1 unless its source allows one.
    @Published private(set) var rate: Float = 1

    /// The stream behind a minimized live item, so the full player can
    /// bring its video back.
    @Published private(set) var liveStream: LiveStream?

    /// The full player (or a minimized stream's window) is open. On iPhone
    /// and iPad the app shell presents it (`PlayerSheetHost`), not the mini
    /// player: typing hides the dock, and a sheet the dock presented went
    /// with it.
    @Published var showsPlayer = false

    /// Off, the whole queue over again, or this song over again.
    enum RepeatMode: CaseIterable {
        case off, all, one
    }

    /// The queue is in shuffled order; turning it off puts back the order
    /// it was played in.
    @Published private(set) var isShuffled = false
    @Published var repeatMode: RepeatMode = .off {
        didSet { refreshRemoteCommandStates() }
    }
    private var unshuffledQueue: [PlayerTrack] = []
    /// The minimized clip's asset and the time to start at.
    var videoHandOff: VideoHandOff?
    /// A minimized clip is seeking to the viewer's time before it plays: it
    /// already counts as playing (the session and the bar's button), so the
    /// paused player in the meantime must not flip that back. An episode
    /// seeking to where it was left waits the same way.
    private var awaitsHandOffSeek = false
    /// Where the item being loaded starts, once (AudioResumeStore).
    private var pendingResume: (id: String, seconds: Double)?

    var current: PlayerTrack? { queue.indices.contains(index) ? queue[index] : nil }
    /// The player behind a live item. The stream window shows its video
    /// rather than opening the stream a second time, so popping out and
    /// back in never stops the sound.
    var livePlayer: AVPlayer? { current?.isLive == true ? player : nil }
    /// A minimized clip, or a stream whose video is on: what the mini bar
    /// draws in its round artwork. A stream only listened to has no video.
    var visiblePlayer: AVPlayer? {
        current?.isVideo == true || (current?.isLive == true && liveShowsVideo) ? player : nil
    }
    /// A live item loads its video only while the stream window or PiP
    /// shows it; otherwise it loads the sound alone (perf review #1).
    @Published private(set) var liveShowsVideo = false
    /// Stream windows and PiP windows showing this player's live video.
    private var liveVideoViewers = 0
    var hasNext: Bool {
        index + 1 < queue.count || (repeatMode == .all && !queue.isEmpty && current?.playsOnce != true)
    }
    /// The songs after this one, in play order, as the full player's Up Next lists them.
    var upNext: ArraySlice<PlayerTrack> { queue.indices.contains(index + 1) ? queue[(index + 1)...] : [] }

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var sceneObservers: [NSObjectProtocol] = []
    private var inBackground = false
    /// The position tick's interval now; nil while there is none.
    private var tickInterval: Double?
    private var statusObservation: NSKeyValueObservation?
    private var bufferingObservation: NSKeyValueObservation?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    private init() {
        player.automaticallyWaitsToMinimizeStalling = true
        refreshTick()
        bufferingObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                // The stream window's own controls play and pause this player
                // too, and iOS pauses it when headphones are unplugged; keep
                // the mini player's button and the lock screen true (review
                // S8). A web page plays elsewhere: this player sits idle.
                let playing = status != .paused
                if !self.awaitsHandOffSeek, let current = self.current, current.source != .web,
                   playing != self.isPlaying {
                    // May come before an interruption's .began (L7).
                    if !playing { self.interruption.watcherSawPause() }
                    self.isPlaying = playing
                    self.updateNowPlaying()
                }
            }
        }
        configureRemoteCommands()
        #if os(iOS)
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeAfterReturning() }
        }
        for (name, background) in [(UIApplication.didEnterBackgroundNotification, true),
                                   (UIApplication.willEnterForegroundNotification, false)] {
            sceneObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.inBackground = background
                    self?.refreshTick()
                    if background { ValueStreamService.shared.leftForeground() }
                }
            })
        }
        #endif
        AudioSessionManager.shared.pauseAppAudio = { [weak self] in
            MainActor.assumeIsolated { self?.pause() }
        }
        #if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.handleInterruption(note) }
        }
        #endif
    }

    // MARK: - Public controls

    /// Plays Wavlake `tracks` from `startIndex`; the rest queue up after it.
    func play(_ tracks: [WavlakeTrack], startAt startIndex: Int = 0) {
        play(tracks: tracks.map(PlayerTrack.init), startAt: startIndex)
    }

    /// Listens to a live stream: sound only, in the mini player and on the
    /// lock screen. Replaces whatever was queued.
    func playLive(stream: LiveStream, item: PlayerTrack) {
        play(tracks: [item], startAt: 0)
        liveStream = stream
    }

    func play(tracks: [PlayerTrack], startAt startIndex: Int = 0) {
        guard tracks.indices.contains(startIndex) else { return }
        // One thing at a time: a minimized web page closes.
        if current?.source == .web { WebAudioSession.shared.close() }
        liveStream = nil
        liveVideoViewers = 0
        liveShowsVideo = false
        isShuffled = false
        unshuffledQueue = []
        queue = tracks
        index = startIndex
        loadCurrent(autoplay: true)
    }

    /// Plays `tracks` in a random order, with shuffle showing as on, so
    /// turning it off goes back to the list's own order.
    func playShuffled(_ tracks: [WavlakeTrack]) {
        guard !tracks.isEmpty else { return }
        let ordered = tracks.map(PlayerTrack.init)
        play(tracks: ordered.shuffled())
        unshuffledQueue = ordered
        isShuffled = true
    }

    /// Shuffles everything but the song playing, which keeps playing at the
    /// top; off, the original order comes back with the current song in place.
    func toggleShuffle() {
        guard let track = current, !track.isLive else { return }
        if isShuffled {
            let restored = unshuffledQueue.isEmpty ? queue : unshuffledQueue
            queue = restored
            index = restored.firstIndex { $0.id == track.id } ?? 0
            unshuffledQueue = []
            isShuffled = false
        } else {
            unshuffledQueue = queue
            var rest = queue
            rest.remove(at: index)
            queue = [track] + rest.shuffled()
            index = 0
            isShuffled = true
        }
        refreshRemoteCommandStates()
    }

    /// Off → repeat all → repeat one → off.
    func cycleRepeat() {
        let modes = RepeatMode.allCases
        repeatMode = modes[(modes.firstIndex(of: repeatMode)! + 1) % modes.count]
    }

    /// Plays the queue's song at `position`, from Up Next.
    func jump(to position: Int) {
        guard queue.indices.contains(position), position != index else { return }
        index = position
        loadCurrent(autoplay: true)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard let track = current, !AudioSessionManager.shared.callIsActive else { return }
        pausedByInterruption = false
        if track.source == .web {
            stopOtherPiP()
            activateSession()
            WebAudioSession.shared.play()
            isPlaying = true
            updateNowPlaying()
            return
        }
        // A live stream picks up where the broadcast is now. Its paused item
        // was left behind the live window — another app playing video stops
        // ours, and on coming back `play()` on that item did nothing — so it
        // is loaded fresh. A failed item of any kind is too.
        if track.isLive || player.currentItem == nil || player.currentItem?.status == .failed {
            loadCurrent(autoplay: false)
        }
        startPlayback()
    }

    private func startPlayback() {
        // Nothing of ours plays into a live voice session.
        if AudioSessionManager.shared.callIsActive {
            awaitsHandOffSeek = false
            isPlaying = false
            updateNowPlaying()
            return
        }
        stopOtherPiP()
        activateSession()
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    /// One thing at a time: a PiP video with its own sound closes when this
    /// player starts, unless PiP is showing this player's own stream
    /// (livestream review S6). Closing it pauses that video.
    private func stopOtherPiP() {
        let pip = PiPManager.shared
        guard pip.isPiPActive, !pip.isShowing(player: player) else { return }
        pip.stop()
    }

    /// Set when another app took the sound from a playing live stream, so
    /// coming back to the app carries on with it (`resumeAfterReturning`).
    private var pausedByInterruption = false

    /// Whether the current audio interruption stopped something playing,
    /// so its end resumes only what it paused (L7: InterruptionResume).
    private var interruption = InterruptionResume()

    /// Coming back to the app: a live stream that was playing until another
    /// app took the sound plays again, unless that app is still playing (L13).
    /// Songs, and anything the owner paused, stay paused.
    func resumeAfterReturning() {
        #if os(iOS)
        let otherAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        #else
        let otherAudioPlaying = false
        #endif
        guard LiveForegroundResume.shouldPlay(
            pausedByInterruption: pausedByInterruption, isLive: current?.isLive == true,
            isPlaying: isPlaying, otherAudioPlaying: otherAudioPlaying) else { return }
        resume()
    }

    func pause() {
        noteResumePosition(flush: true)
        pausedByInterruption = false
        interruption.ownerStopped()
        if current?.source == .web { WebAudioSession.shared.pause() }
        player.pause()
        isPlaying = false
        if let track = current, !track.isLive {
            ValueStreamService.shared.observe(track, elapsed: elapsed, rate: Double(player.defaultRate), playing: false)
        }
        updateNowPlaying()
    }

    func next() {
        guard hasNext else { return }
        index = index + 1 < queue.count ? index + 1 : 0
        loadCurrent(autoplay: true)
    }

    /// Back to the previous track, or to the start of this one when it has
    /// played for more than a few seconds — the way every music app does it.
    func previous() {
        if current?.isLive == true { return }
        if elapsed > 3 || index == 0 {
            seek(to: 0)
        } else {
            index -= 1
            loadCurrent(autoplay: true)
        }
    }

    func seek(to seconds: Double) {
        if current?.source == .web {
            WebAudioSession.shared.seek(to: max(0, seconds))
        } else {
            player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
        }
        elapsed = max(0, seconds)
        noteResumePosition()
        updateNowPlaying()
    }

    /// Sets the speed of an item whose source allows one, and keeps it
    /// with the item in the queue.
    func setSpeed(_ newRate: Float) {
        guard current?.allowsSpeed == true else { return }
        rate = newRate
        queue[index].rate = newRate
        player.defaultRate = newRate
        if isPlaying { player.rate = newRate }
        updateNowPlaying()
    }

    /// A stream window or PiP started (or stopped) showing this player's
    /// live video. The item is loaded again for the change, video and sound
    /// or sound alone, which rejoins the broadcast: a second or two of
    /// buffering, against ~6 Mbps of video nobody sees (perf review #1).
    func liveVideoShown(_ shown: Bool) {
        liveVideoViewers = max(0, liveVideoViewers + (shown ? 1 : -1))
        let on = liveVideoViewers > 0
        guard on != liveShowsVideo else { return }
        liveShowsVideo = on
        // Paused, the next Play loads the stream fresh anyway.
        guard current?.isLive == true, isPlaying else { return }
        loadCurrent(autoplay: true)
    }

    /// Stops and clears the queue; the mini player goes away.
    func stop() {
        // ✕ on a web page closes it: paused, blanked and let go.
        if current?.source == .web { WebAudioSession.shared.close() }
        noteResumePosition(flush: true)
        pendingResume = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        liveStream = nil
        liveVideoViewers = 0
        liveShowsVideo = false
        videoHandOff = nil
        awaitsHandOffSeek = false
        isShuffled = false
        unshuffledQueue = []
        index = 0
        isPlaying = false
        elapsed = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        deactivateSession()
    }

    // MARK: - A minimized web page (Audio plan B9)

    /// A minimized page that plays becomes the player's one item: the pill,
    /// the lock screen and the one-at-a-time rule come from here, and the
    /// page itself is driven through `WebAudioSession`.
    func playWeb(_ state: WebMediaDriver.State?, pageTitle: String, host: String) {
        if current?.source != .web {
            player.pause()
            player.replaceCurrentItem(with: nil)
            liveStream = nil
            videoHandOff = nil
            awaitsHandOffSeek = false
            pendingResume = nil
            isShuffled = false
            unshuffledQueue = []
            queue = [WebAudioRules.track(state, pageTitle: pageTitle, host: host)]
            index = 0
            rate = 1
            elapsed = state?.currentTime ?? 0
            duration = state?.duration ?? 0
            stopOtherPiP()
            activateSession()
            refreshRemoteCommandStates()
            loadArtwork(for: queue[0])
        }
        webStateChanged(state, pageTitle: pageTitle, host: host)
    }

    /// The page's latest answer (polled every half second).
    func webStateChanged(_ state: WebMediaDriver.State?, pageTitle: String, host: String) {
        guard let state, let old = current, old.source == .web else { return }
        let track = WebAudioRules.track(state, pageTitle: pageTitle, host: host)
        let changed = track != old
        if changed { queue[index] = track }
        if track.artworkURL != old.artworkURL { loadArtwork(for: track) }
        if track.isLive != old.isLive { refreshRemoteCommandStates() }
        let expected = elapsed + (isPlaying ? 0.5 * Double(rate) : 0)
        let jumped = abs(state.currentTime - expected) > 1.5
        elapsed = state.currentTime
        duration = state.duration ?? 0
        let playingChanged = state.playing != isPlaying
        if playingChanged { isPlaying = state.playing }
        // The system runs the lock screen's clock on its own between these.
        if changed || jumped || playingChanged { updateNowPlaying() }
    }

    /// The page went back to the browser screen: off the player, the page
    /// itself untouched.
    func detachWebSource() {
        guard current?.source == .web else { return }
        artworkTask?.cancel()
        artwork = nil
        queue = []
        index = 0
        isPlaying = false
        elapsed = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Loading

    private func loadCurrent(autoplay: Bool) {
        guard let track = current, let url = MediaCacheService.offMeshURL(track.audioURL) else { return }
        let item = handedOverItem(for: track, url: url) ?? makeItem(url: url, isLive: track.isLive)
        pendingResume = track.isLive || track.isVideo ? nil
            : AudioResumeStore.shared.start(for: track).map { (track.id, $0) }
        // A minimized clip picks up at the viewer's time, then plays; so does
        // an episode at the place it was left.
        let seeksFirst = autoplay && (waitsForHandOffSeek(track) || pendingResume != nil)
        awaitsHandOffSeek = seeksFirst
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let seconds = item.duration.seconds
            Task { @MainActor in
                guard let self else { return }
                if seconds.isFinite, seconds > 0 { self.duration = seconds }
                if item.status == .readyToPlay, self.player.currentItem === item,
                   let start = self.takeHandOffStart(for: track) ?? self.takeResumeStart(for: track) {
                    self.elapsed = start
                    self.player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                                     toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                        Task { @MainActor in
                            guard self.player.currentItem === item else { return }
                            self.awaitsHandOffSeek = false
                            // Paused from the bar during the seek: stay paused.
                            if autoplay && self.isPlaying { self.startPlayback() } else { self.updateNowPlaying() }
                        }
                    }
                }
                if item.status == .failed, self.player.currentItem === item {
                    self.awaitsHandOffSeek = false
                    self.pendingResume = nil
                    self.dropHandOffStart(for: track)
                }
                // Past an unplayable song, but never round again under repeat
                // all: a queue where nothing plays would spin forever.
                guard item.status == .failed, self.current?.audioURL == url else { return }
                if self.index + 1 < self.queue.count {
                    self.next()
                } else if let track = self.current,
                          MiniPlayerEnd.shouldClear(isVideo: track.isVideo, isLive: track.isLive, ended: false, failed: true) {
                    // A dead stream or clip leaves the mini player (L12).
                    self.stop()
                } else {
                    // Nothing left to play — a stream whose host stopped, say.
                    // Left "playing", it would keep video surfaces from ever
                    // handing the sound back to other apps.
                    self.isPlaying = false
                    self.updateNowPlaying()
                    self.handSessionBack()
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackEnded() }
        }
        elapsed = pendingResume?.seconds ?? 0
        duration = Double(track.duration ?? 0)
        // A clip reopened full screen can set its speed on this player;
        // anything without a speed of its own plays at 1×.
        rate = track.allowsSpeed ? AudioPlaybackRules.clampedSpeed(track.rate) : 1
        player.defaultRate = rate
        refreshRemoteCommandStates()
        // Whatever played before must not run the clip from 0:00 meanwhile.
        if seeksFirst { player.pause() }
        player.replaceCurrentItem(with: item)
        refreshTick()
        loadArtwork(for: track)
        if seeksFirst {
            // The sound is this clip's from the tap: the viewer letting go of
            // the session mid-seek must not hand it back to other apps.
            activateSession()
            isPlaying = true
            updateNowPlaying()
        } else if autoplay {
            startPlayback()
        } else {
            updateNowPlaying()
        }
    }

    /// A live HLS stream plays through `HLSLowLatencyStripper`: zap.stream's
    /// low-latency playlists fail outright in AVPlayer, and plain live HLS
    /// plays everywhere, a couple of seconds further behind.
    ///
    /// Live here is sound only unless a window shows it, but a stream's HLS
    /// variants carry its video, and AVPlayer picks the best one the network
    /// allows, kept running by the audio background mode. Sound only, the
    /// master is cut down to its audio (`HLSSoundOnlyMaster`), and
    /// `SoundOnlyStream` caps whatever variant is left.
    private func makeItem(url: URL, isLive: Bool) -> AVPlayerItem {
        let item: AVPlayerItem
        let soundOnly = isLive && !liveShowsVideo
        if isLive, url.pathExtension.lowercased() == "m3u8",
           let wrapped = HLSLowLatencyStripper.wrap(url, soundOnly: soundOnly) {
            let asset = AVURLAsset(url: wrapped)
            asset.resourceLoader.setDelegate(HLSLowLatencyStripper.shared, queue: HLSLowLatencyStripper.shared.queue)
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        if soundOnly { SoundOnlyStream.limit(item) }
        return item
    }

    private func trackEnded() {
        // A minimized clip plays once: left to loop, it would run on with
        // the screen off.
        // A stream that ended (its host stopped) leaves too (L12).
        if let track = current,
           MiniPlayerEnd.shouldClear(isVideo: track.isVideo, isLive: track.isLive, ended: true, failed: false) { return stop() }
        if let track = current {
            AudioResumeStore.shared.finish(track)
            ValueStreamService.shared.ended(track)
        }
        if repeatMode == .one, current?.isLive != true {
            seek(to: 0)
            resume()
        } else if hasNext {
            next()
        } else {
            isPlaying = false
            seek(to: 0)
            handSessionBack()
        }
    }

    /// The queue is done: other apps get the sound back (review L9),
    /// unless a full-screen video or PiP holds it now.
    private func handSessionBack() {
        guard VideoPlayerCache.shared.activeFullScreenURL == nil else { return }
        AudioSessionManager.shared.enableMixingWithOthers()
    }

    /// The position tick: twice a second for the bar's clock, every ten in
    /// the background (only an episode's place is kept; the lock screen runs
    /// its own clock), none for a live stream, which has no position
    /// (perf review #7).
    private func refreshTick() {
        let interval: Double? = current?.isLive == true ? nil : inBackground ? 10 : 0.5
        guard interval != tickInterval else { return }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        tickInterval = interval
        guard let interval else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: interval, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
    }

    private func tick(_ time: CMTime) {
        let seconds = time.seconds
        guard seconds.isFinite, !awaitsHandOffSeek else { return }
        elapsed = seconds
        if isPlaying { noteResumePosition() }
        // Streaming sats (F4 §4c): counted on the media clock, off by default.
        if let track = current, !track.isLive {
            ValueStreamService.shared.observe(track, elapsed: seconds, rate: Double(player.defaultRate), playing: isPlaying)
        }
    }

    /// Keeps the current episode's place (AudioResumeStore).
    private func noteResumePosition(flush: Bool = false) {
        guard let track = current, !awaitsHandOffSeek else { return }
        AudioResumeStore.shared.note(track, seconds: elapsed, duration: duration, flush: flush)
    }

    /// Where the item being loaded starts, once.
    private func takeResumeStart(for track: PlayerTrack) -> Double? {
        guard let pending = pendingResume, pending.id == track.id else { return nil }
        pendingResume = nil
        return pending.seconds > 0.5 ? pending.seconds : nil
    }

    // MARK: - Audio session

    /// The app runs `.ambient` so muted feed videos never stop your music
    /// from other apps. Music needs `.playback`, which is what keeps it
    /// going in the background and with the ring/silent switch on.
    private func activateSession() {
        // A live voice session owns the audio session until it ends.
        if AudioSessionManager.shared.callIsActive { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        #endif
    }

    private func deactivateSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        #endif
    }

    #if os(iOS)
    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            if interruption.began() {
                isPlaying = false
                pausedByInterruption = current?.isLive == true
                updateNowPlaying()
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(
                rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            // Only what the interruption itself stopped: a stream the live
            // window paused stays paused, or it plays over the window's video.
            if interruption.ended(shouldResume: options.contains(.shouldResume)), current != nil { resume() }
        @unknown default:
            break
        }
    }
    #endif

    // MARK: - Lock screen / Now Playing

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            // A full-screen clip holds the lock screen (VideoNowPlaying).
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            // A full-screen clip holds the lock screen (VideoNowPlaying).
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            // A full-screen clip holds the lock screen (VideoNowPlaying).
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            // A full-screen clip holds the lock screen (VideoNowPlaying).
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            // A full-screen clip holds the lock screen (VideoNowPlaying).
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard !VideoNowPlaying.isActive else { return .commandFailed }
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }
        configureAudioCommands()
    }

    /// Next, Previous and the scrub bar, for the track as it is now. Left
    /// alone while a full-screen clip holds the lock screen; VideoNowPlaying
    /// calls this when it gives it back, so a queue change meanwhile counts.
    func refreshRemoteCommandStates() {
        guard !VideoNowPlaying.isActive else { return }
        let commands = MPRemoteCommandCenter.shared()
        let seekable = current?.isLive != true
        commands.changePlaybackPositionCommand.isEnabled = seekable
        commands.nextTrackCommand.isEnabled = hasNext
        commands.previousTrackCommand.isEnabled = seekable
        refreshAudioCommandStates()
    }

    /// Also called by VideoNowPlaying when a full-screen clip gives the
    /// lock screen back.
    func updateNowPlaying() {
        guard !VideoNowPlaying.isActive else { return }
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
        ]
        if let album = track.albumTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        if track.isLive {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        } else if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }

    private func loadArtwork(for track: PlayerTrack) {
        artworkTask?.cancel()
        artwork = nil
        guard let url = track.artworkURL else { return }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled else { return }
            #if os(iOS)
            guard let image = UIImage(data: data) else { return }
            #else
            guard let image = NSImage(data: data) else { return }
            #endif
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            await MainActor.run {
                guard let self, self.current?.id == track.id else { return }
                self.artwork = art
                self.updateNowPlaying()
            }
        }
    }
}
