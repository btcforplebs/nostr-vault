import Foundation

/// The full-screen player's extra controls, as rules: speed, skip, swipe to
/// seek, and what a live stream leaves out (Logen 2026-11-19: keep our player, add the
/// missing bits). Views in Views/VideoPlayer/VideoExtraControls.swift.
enum VideoPlayerControls {
    /// Speeds offered, in menu order.
    static let speeds: [Float] = [0.5, 1, 1.25, 1.5, 2]

    /// How far the skip buttons and the lock screen's skip go.
    static let skipSeconds: Double = 10

    /// "1×", "1.25×", "0.5×".
    static func speedLabel(_ rate: Float) -> String {
        let text = rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", rate)
        return "\(text)×"
    }

    /// Where a skip of `by` seconds from `current` lands: never before the
    /// start, and never past the end when the length is known.
    static func skipTarget(current: Double, by: Double, duration: Double?) -> Double {
        let target = max(0, (current.isFinite ? current : 0) + by)
        guard let duration, duration.isFinite, duration > 0 else { return target }
        return min(target, duration)
    }

    /// Play at the end of a clip starts it over.
    static func startsOver(current: Double, duration: Double) -> Bool {
        duration > 0 && current.isFinite && current >= duration - 0.25
    }

    /// A live stream has no speed or skip: it plays at the broadcast's edge.
    static func showsSpeedAndSkip(isLive: Bool) -> Bool { !isLive }

    /// A live stream has no scrubber or times, which were dead and read
    /// 0:00: a LIVE badge stands there instead (Logen 2026-12-05).
    static func showsTimeline(isLive: Bool) -> Bool { !isLive }

    /// The lock screen's line (L8): a live stream's own title, "Live" when
    /// it has none; a clip is "Video".
    static func nowPlayingTitle(isLive: Bool, streamTitle: String?) -> String {
        guard isLive else { return "Video" }
        let title = streamTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "Live" : title
    }

    // MARK: Swipe to seek (Logen 2026-12-05, RESEARCH/NV_VIDEO_CONTROLS_2026_12_05.md)

    enum SwipeSeekMode: Equatable {
        /// Nothing pages sideways here (Reels, a single video, the Mac's
        /// sheet): a plain sideways swipe seeks.
        case plain
        /// A sideways swipe pages: hold first, then slide to seek, so a
        /// quick swipe still turns the page.
        case holdThenSlide
        /// A live stream, or a zoomed-in clip whose drag pans.
        case off
    }

    static func swipeSeekMode(isLive: Bool, canPage: Bool, zoomed: Bool) -> SwipeSeekMode {
        if isLive || zoomed { return .off }
        return canPage ? .holdThenSlide : .plain
    }

    /// How long a finger rests before a slide seeks instead of paging.
    static let swipeSeekHold: Double = 0.3

    /// Seconds one full-width swipe moves. A shorter clip spans the width.
    static let swipeSeekFullWidth: Double = 90

    /// Where a sideways slide of `dx` points on a `width`-wide video lands,
    /// from where the clip was when the slide began.
    static func swipeSeekTarget(start: Double, dx: Double, width: Double, duration: Double?) -> Double {
        guard width > 0, dx.isFinite else { return skipTarget(current: start, by: 0, duration: duration) }
        var span = swipeSeekFullWidth
        if let duration, duration.isFinite, duration > 0 { span = min(span, duration) }
        return skipTarget(current: start, by: dx / width * span, duration: duration)
    }

    /// "+0:12", "−1:12": how far the slide moves.
    static func seekDeltaLabel(from start: Double, to target: Double) -> String {
        let delta = (target.isFinite ? target : 0) - (start.isFinite ? start : 0)
        return (delta < 0 ? "−" : "+") + clock(abs(delta))
    }

    /// "0:42 / 1:03", or "0:42" while the length is unknown.
    static func seekPositionLabel(_ target: Double, duration: Double?) -> String {
        guard let duration, duration.isFinite, duration > 0 else { return clock(target) }
        return clock(target) + " / " + clock(duration)
    }

    /// "0:42", "1:02:05".
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Which full-screen page has the sound while the viewer slides between two:
/// the next page appears before the last one goes.
enum FullScreenTurn {
    enum Ready: Equatable { case play, wait, standDown }

    /// A page's player is ready: play, wait for its turn (another page has
    /// it and may slide back out), or stand down (this page is gone).
    static func ready(onScreen: Bool, isMine: Bool) -> Ready {
        guard onScreen else { return .standDown }
        return isMine ? .play : .wait
    }

    /// A page going away hands the turn back only when no other page took it.
    static func handsBack(active: URL?, mine: URL) -> Bool { active == nil || active == mine }
}

enum VideoCacheRules {
    /// One clip with sound at a time: the others to pause when one starts.
    /// A muted clip is silent, so it plays on.
    static func silenced<Key: Hashable>(_ players: [(key: Key, playing: Bool, muted: Bool)], starting: Key?) -> [Key] {
        players.filter { $0.key != starting && $0.playing && !$0.muted }.map(\.key)
    }

    /// The player to drop when more than `limit` are kept, oldest first;
    /// never one that is being watched.
    static func evicted(order: [URL], limit: Int, watched: (URL) -> Bool) -> URL? {
        order.count > limit ? order.first { !watched($0) } : nil
    }
}
