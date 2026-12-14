import OSLog
import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@available(macOS 15.0, iOS 18.0, *)
private struct ScrollChromeModifier: ViewModifier {
    var isAtTopBinding: Binding<Bool>?

    /// Per-frame bookkeeping. A plain class held in `@State`, so writing it
    /// every frame does not invalidate this modifier (and re-emit the whole
    /// scroll content) the way a `@State` value write would.
    private final class Tracker {
        var phase: ScrollPhase = .idle
        var lastOffset: CGFloat?
        /// Direction of the finger's most recent movement, +1 = down the list.
        var lastDirection: CGFloat = 0
        /// Set when a fling has already chosen where the bars go; the rest
        /// of that deceleration no longer moves them.
        var committed = false
    }

    @State private var tracker = Tracker()
    /// Whether this list is moving, for `cleanTap` rows inside it.
    @State private var motion = ScrollMotion()

    func body(content: Content) -> some View {
        content
            .environment(\.scrollMotion, motion)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                // Offset from the top of the content, clamped to the
                // scrollable range, so rubber-banding past either end
                // produces no movement.
                let top = geo.contentOffset.y + geo.contentInsets.top
                let maxOffset = max(0, geo.contentSize.height + geo.contentInsets.top
                                    + geo.contentInsets.bottom - geo.containerSize.height)
                return min(max(top, 0), maxOffset)
            } action: { _, offset in
                motion.moved()
                handle(offset: offset)
            }
            .onScrollPhaseChange { _, newPhase, context in
                motion.phaseIsIdle = newPhase == .idle
                motion.moved()
                #if DEBUG
                CleanTapRule.log.notice("clean tap: phase \(String(describing: newPhase))")
                #endif
                handle(phase: newPhase, velocity: context.velocity?.dy)
            }
    }

    private var chrome: ChromeCollapse { .shared }

    private var isPinnedOpen: Bool {
        ConfigService.shared.config.disableTabBarAnimation || chrome.keepsOpen
    }

    /// The bars can be at most this folded at a given offset, so the top of
    /// a list always shows them in full and a list shorter than `distance`
    /// can only fold them partway (and then settles them back open).
    private func ceiling(at offset: CGFloat) -> CGFloat {
        offset / ChromeCollapse.distance
    }

    private func handle(offset: CGFloat) {
        let last = tracker.lastOffset
        tracker.lastOffset = offset

        if let binding = isAtTopBinding {
            let atTop = offset <= 10
            if atTop != binding.wrappedValue { binding.wrappedValue = atTop }
        }

        if isPinnedOpen {
            if chrome.progress != 0 { chrome.track(0) }
            return
        }

        switch tracker.phase {
        case .interacting, .decelerating:
            // Only the finger and its fling move the bars. A programmatic
            // scroll (.animating) or a content change while idle — new notes
            // inserted above, a restored position, load-more — does not.
            guard let last, !tracker.committed else { break }
            let delta = offset - last
            if delta != 0 { tracker.lastDirection = delta > 0 ? 1 : -1 }
            chrome.track(min(chrome.progress + delta / ChromeCollapse.distance,
                             ceiling(at: offset)))
            return
        default:
            break
        }

        // Whatever moved the list, arriving at the top shows the bars.
        let cap = ceiling(at: offset)
        if chrome.progress > cap {
            if tracker.phase == .animating { chrome.track(cap) } else { chrome.settle(to: cap) }
        }
    }

    private func handle(phase newPhase: ScrollPhase, velocity: CGFloat?) {
        let oldPhase = tracker.phase
        tracker.phase = newPhase
        guard !isPinnedOpen else { return }
        let offset = tracker.lastOffset ?? 0
        let canFold = ceiling(at: offset) >= 1

        switch newPhase {
        case .interacting:
            tracker.committed = false
            tracker.lastDirection = 0
        case .decelerating:
            // Lifting the finger mid-fling: a fast fling picks its end now.
            // Direction comes from the finger's last movement; only the
            // velocity's magnitude is used.
            if oldPhase == .interacting, let velocity,
               abs(velocity) >= ChromeCollapse.flingVelocity, tracker.lastDirection != 0 {
                chrome.settle(to: tracker.lastDirection > 0 && canFold ? 1 : 0)
                tracker.committed = true
            }
        case .idle:
            tracker.committed = false
            // Never leave the bars half-folded.
            let p = chrome.progress
            guard p > 0, p < 1 else { return }
            chrome.settle(to: p >= 0.5 && canFold ? 1 : 0)
        default:
            break
        }
    }
}

extension View {
    @ViewBuilder
    func scrollDirectionTracking(feedService: FeedService, isAtTop: Binding<Bool>? = nil) -> some View {
        if #available(macOS 15.0, iOS 18.0, *) {
            self.modifier(ScrollChromeModifier(isAtTopBinding: isAtTop))
        } else {
            self
        }
    }
}

// MARK: - Clean taps

/// Whether a list is moving: dragged, coasting, or scrolled by code. A plain
/// class, written every frame of a scroll without redrawing anything.
final class ScrollMotion {
    var phaseIsIdle = true
    private var lastMove: CFTimeInterval = 0

    func moved() { lastMove = CACurrentMediaTime() }

    /// Idle, and the offset hasn't changed for `quiet` seconds. A coasting
    /// list changes its offset every frame, so a touch that stops one finds
    /// a move only a frame or two before it.
    func isStill(quiet: CFTimeInterval) -> Bool {
        phaseIsIdle && CACurrentMediaTime() - lastMove > quiet
    }
}

private struct ScrollMotionKey: EnvironmentKey {
    static let defaultValue: ScrollMotion? = nil
}

extension EnvironmentValues {
    var scrollMotion: ScrollMotion? {
        get { self[ScrollMotionKey.self] }
        set { self[ScrollMotionKey.self] = newValue }
    }
}

/// What a clean tap allows (Logen 12-13): a post opens only on a tap that
/// lands while the list is still and doesn't move. A touch that stops a
/// coast, or one that slides, never opens one.
enum CleanTapRule {
    /// Finger jitter on a still press; anything more is a slide.
    static let maxTravel: CGFloat = 2
    /// How long the list must have been still before the finger came down.
    static let quietBeforeDown: CFTimeInterval = 0.12
    /// At the tap's end: covers the press itself. A touch that stops a coast
    /// can end its tap before the drag below sees it go down, so this is
    /// what catches it.
    static let quietAtEnd: CFTimeInterval = 0.4
    /// A record older than this belongs to an earlier touch (one the scroll
    /// took over, which never reports its end).
    static let recordLife: CFTimeInterval = 1.5

    #if DEBUG
    static let log = Logger(subsystem: "com.bitvora.haven", category: "CleanTap")
    #endif

    static func opens(listStillAtDown: Bool, travel: CGFloat) -> Bool {
        listStillAtDown && travel <= maxTravel
    }
}

/// One touch's record. A class so the watcher's per-move writes don't
/// redraw the row.
final class CleanTapTouch {
    var start: CGPoint?
    var downAt: CFTimeInterval = 0
    var listStillAtDown = true
    var travel: CGFloat = 0

    func down(at point: CGPoint, listStill: Bool) {
        start = point
        downAt = CACurrentMediaTime()
        listStillAtDown = listStill
        travel = 0
        #if DEBUG
        CleanTapRule.log.notice("clean tap: down still=\(listStill)")
        #endif
    }

    func moved(to point: CGPoint) {
        guard let start else { return }
        travel = max(travel, hypot(point.x - start.x, point.y - start.y))
    }
}

private struct CleanTapModifier: ViewModifier {
    let action: () -> Void
    @Environment(\.scrollMotion) private var motion
    @State private var touch = CleanTapTouch()

    func body(content: Content) -> some View {
        content
            .onTapGesture {
                let listStill = motion?.isStill(quiet: CleanTapRule.quietAtEnd) ?? true
                // No fresh record: the watcher hasn't seen this touch (VoiceOver,
                // keyboard, an OS without it), so only the list counts.
                let fresh = touch.start != nil
                    && CACurrentMediaTime() - touch.downAt < CleanTapRule.recordLife
                let opens = listStill && (!fresh
                    || CleanTapRule.opens(listStillAtDown: touch.listStillAtDown, travel: touch.travel))
                #if DEBUG
                CleanTapRule.log.notice("clean tap: list=\(listStill) fresh=\(fresh) down=\(touch.listStillAtDown) travel=\(touch.travel) opens=\(opens)")
                #endif
                touch.start = nil
                if opens { action() }
            }
            .modifier(CleanTapWatch(touch: touch, motion: motion))
    }
}

/// Watches the finger under a row without ever taking it. A SwiftUI
/// `DragGesture` can't do this: on the row it stops the list scrolling, and
/// added inside the tap it stops the tap.
private struct CleanTapWatch: ViewModifier {
    let touch: CleanTapTouch
    let motion: ScrollMotion?

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.gesture(TouchWatchGesture(touch: touch, motion: motion))
        } else {
            content
        }
        #else
        if #available(macOS 26.0, *) {
            content.gesture(TouchWatchGesture(touch: touch, motion: motion))
        } else {
            content
        }
        #endif
    }
}

#if os(iOS)
/// Never recognizes: it records the touch and fails when it ends, so the
/// scroll, the tap and any link inside all carry on as if it weren't there.
private final class TouchWatchRecognizer: UIGestureRecognizer {
    var touch: CleanTapTouch?
    var motion: ScrollMotion?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first else { return }
        touch?.down(at: t.location(in: nil),
                    listStill: motion?.isStill(quiet: CleanTapRule.quietBeforeDown) ?? true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touches.first else { return }
        touch?.moved(to: t.location(in: nil))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { touch?.moved(to: t.location(in: nil)) }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }
}

@available(iOS 18.0, *)
private struct TouchWatchGesture: UIGestureRecognizerRepresentable {
    let touch: CleanTapTouch
    let motion: ScrollMotion?

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> TouchWatchRecognizer {
        let r = TouchWatchRecognizer()
        r.cancelsTouchesInView = false
        r.delaysTouchesBegan = false
        r.delaysTouchesEnded = false
        r.delegate = context.coordinator
        r.touch = touch
        r.motion = motion
        return r
    }

    func updateUIGestureRecognizer(_ r: TouchWatchRecognizer, context: Context) {
        r.touch = touch
        r.motion = motion
    }
}
#else
/// The Mac's twin: a click that drags at all, or lands while the list
/// still coasts from a trackpad flick, never opens a post.
private final class TouchWatchRecognizer: NSGestureRecognizer {
    var touch: CleanTapTouch?
    var motion: ScrollMotion?

    override func mouseDown(with event: NSEvent) {
        touch?.down(at: event.locationInWindow,
                    listStill: motion?.isStill(quiet: CleanTapRule.quietBeforeDown) ?? true)
    }

    override func mouseDragged(with event: NSEvent) {
        touch?.moved(to: event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        touch?.moved(to: event.locationInWindow)
        state = .failed
    }
}

@available(macOS 26.0, *)
private struct TouchWatchGesture: NSGestureRecognizerRepresentable {
    let touch: CleanTapTouch
    let motion: ScrollMotion?

    final class Coordinator: NSObject, NSGestureRecognizerDelegate {
        func gestureRecognizer(_ g: NSGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeNSGestureRecognizer(context: Context) -> TouchWatchRecognizer {
        let r = TouchWatchRecognizer()
        r.delaysPrimaryMouseButtonEvents = false
        r.delegate = context.coordinator
        r.touch = touch
        r.motion = motion
        return r
    }

    func updateNSGestureRecognizer(_ r: TouchWatchRecognizer, context: Context) {
        r.touch = touch
        r.motion = motion
    }
}
#endif

extension View {
    /// `onTapGesture` for opening a post from a feed: ignored when the touch
    /// stopped a moving list or slid. See `CleanTapRule`.
    func cleanTap(perform action: @escaping () -> Void) -> some View {
        modifier(CleanTapModifier(action: action))
    }
}
