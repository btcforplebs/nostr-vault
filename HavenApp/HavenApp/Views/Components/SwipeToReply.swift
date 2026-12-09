import SwiftUI
#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#else
import AppKit
#endif

/// Swipe a chat bubble to the left to reply to it (Logen 2026-12-08): the
/// row follows the finger, a reply arrow fades in at its trailing edge, and
/// past `threshold` a light tap says letting go will reply. It calls the same
/// `onReply` the long-press Reply does.
///
/// On iOS the drag is a system pan, not a SwiftUI `DragGesture`: on iOS 18 a
/// SwiftUI drag on scroll content stopped scrolling and taps even attached
/// alongside (VideoSwipeSeek, 2026-12-05). The pan fails as soon as a drag
/// sets off up, down or to the right, so the chat still scrolls, the
/// keyboard still follows a drag down, and the long press still opens the
/// menu. On the Mac a two-finger trackpad swipe over the bubble does it.
/// Where neither is available (iOS 17), long-press Reply stays the way in;
/// VoiceOver gets a named "Reply" action on the bubble itself (GroupBubble,
/// MessageBubbleView), not here: on the row it would merge the bubble into
/// one element.
struct SwipeToReply: ViewModifier {
    /// Nil turns the swipe off (can't sign, still sending).
    let onReply: (() -> Void)?

    /// How far left the row must go before letting go replies.
    static let threshold: CGFloat = 56
    /// The row stops following the finger a little past the threshold.
    static let maxPull: CGFloat = 84

    /// How far left the row sits now (0 or negative).
    @State private var offset: CGFloat = 0
    @State private var armed = false

    func body(content: Content) -> some View {
        if let onReply {
            content
                .offset(x: offset)
                .background(alignment: .trailing) { arrow }
                .sensoryFeedback(trigger: armed) { _, now in now ? .impact(weight: .light) : nil }
                .modifier(SwipeToReplyGesture(handlers: .init(slid: slide, ended: { finish(onReply) })))
        } else {
            content
        }
    }

    private var progress: CGFloat { min(1, -offset / Self.threshold) }

    private var arrow: some View {
        Image(systemName: "arrowshape.turn.up.left.fill")
            .font(.appSystem(size: 15, weight: .semibold))
            .foregroundColor(armed ? .onAccent : .secondary)
            .frame(width: 32, height: 32)
            .background(Circle().fill(armed ? Color.havenPurple : Color.platformSecondaryGroupedBackground))
            .scaleEffect(0.6 + 0.4 * progress)
            .opacity(Double(progress))
            .padding(.trailing, 8)
            .animation(Motion.control, value: armed)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// `dx` is the finger's sideways travel since the swipe began; only
    /// leftward counts, with a rubber band past the threshold.
    private func slide(_ dx: CGFloat) {
        offset = -Self.pull(-dx)
        let past = -offset >= Self.threshold
        if past != armed { armed = past }
    }

    private func finish(_ onReply: () -> Void) {
        if armed { onReply() }
        armed = false
        withAnimation(Motion.snapBack) { offset = 0 }
    }

    /// Leftward travel to how far the row moves: one to one up to the
    /// threshold, then slower, never past `maxPull`.
    static func pull(_ left: CGFloat) -> CGFloat {
        guard left > 0 else { return 0 }
        guard left > threshold else { return left }
        let extra = left - threshold, room = maxPull - threshold
        return threshold + room * (1 - 1 / (1 + extra / room))
    }
}

struct SwipeToReplyHandlers {
    /// Sideways travel since the swipe began, negative to the left.
    let slid: (CGFloat) -> Void
    let ended: () -> Void
}

/// Attaches the platform's swipe, or nothing where it can't be hosted.
private struct SwipeToReplyGesture: ViewModifier {
    let handlers: SwipeToReplyHandlers

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.gesture(LeftPanRecognizer(handlers: handlers))
        } else {
            content
        }
        #else
        content.modifier(TrackpadSwipe(handlers: handlers))
        #endif
    }
}

#if os(iOS)
/// A pan that only starts to the left: a drag that sets off up, down or
/// right fails it at once, so the scroll view (or the swipe back) gets it.
private final class LeftPan: UIPanGestureRecognizer {
    private var origin: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if origin == nil { origin = touches.first?.location(in: view) }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible, let origin, let point = touches.first?.location(in: view) {
            let dx = point.x - origin.x, dy = point.y - origin.y
            if hypot(dx, dy) >= 10, dx > -abs(dy) * 1.5 {
                state = .failed
                return
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        origin = nil
        super.reset()
    }
}

@available(iOS 18.0, *)
private struct LeftPanRecognizer: UIGestureRecognizerRepresentable {
    let handlers: SwipeToReplyHandlers

    func makeUIGestureRecognizer(context: Context) -> LeftPan {
        let pan = LeftPan()
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: LeftPan, context: Context) {
        switch pan.state {
        case .began, .changed: handlers.slid(pan.translation(in: pan.view).x)
        case .ended, .cancelled, .failed: handlers.ended()
        default: break
        }
    }
}
#else
/// A two-finger sideways swipe on the trackpad while the pointer is over the
/// bubble. A swipe that sets off up or down is left to the chat's scrolling;
/// the coasting after the fingers lift is ignored.
private struct TrackpadSwipe: ViewModifier {
    let handlers: SwipeToReplyHandlers
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onHover { inside in inside ? start() : stop() }
            .onDisappear(perform: stop)
    }

    private func start() {
        guard monitor == nil else { return }
        let tracker = TrackpadSwipeTracker(handlers: handlers)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { tracker.handle($0) }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private final class TrackpadSwipeTracker {
    let handlers: SwipeToReplyHandlers
    private var dx: CGFloat = 0, dy: CGFloat = 0
    /// Nil until the first ~10 pt say which way; true once it is ours.
    private var sideways: Bool?

    init(handlers: SwipeToReplyHandlers) { self.handlers = handlers }

    func handle(_ event: NSEvent) -> NSEvent? {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return event }
        if event.phase.contains(.began) {
            dx = 0; dy = 0; sideways = nil
        }
        // Natural scrolling reports where the content goes, which is where the fingers go.
        let flip: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        dx += event.scrollingDeltaX * flip
        dy += event.scrollingDeltaY * flip
        if sideways == nil, hypot(dx, dy) >= 10 { sideways = dx < -abs(dy) * 1.5 }
        let ending = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        guard sideways == true else {
            if ending { sideways = nil }
            return event
        }
        if ending {
            sideways = nil
            handlers.ended()
        } else {
            handlers.slid(dx)
        }
        return nil
    }
}
#endif

extension View {
    /// Swipe left to reply; see `SwipeToReply`. Nil turns it off.
    func swipeToReply(_ onReply: (() -> Void)?) -> some View {
        modifier(SwipeToReply(onReply: onReply))
    }
}
