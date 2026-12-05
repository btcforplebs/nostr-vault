import SwiftUI
import AVFoundation
#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#endif

// MARK: - Swipe to seek

/// A sideways slide on a big clip moves it back or forward (Logen
/// 2026-12-05). Where nothing pages sideways, a plain swipe seeks; where a
/// pager is, the finger rests a moment first, so a quick swipe still turns
/// the page. Rules in `VideoPlayerControls`; while sliding, a pill in the
/// middle shows how far and where it lands, and the clip follows the finger.
struct VideoSwipeSeek: ViewModifier {
    /// Nil while the clip is still loading: no gesture yet.
    let player: AVPlayer?
    let mode: VideoPlayerControls.SwipeSeekMode
    /// Every step of a slide, so the player can show its controls.
    var onActivity: (() -> Void)? = nil

    /// Where the clip was when the slide began; nil while not sliding.
    @State private var start: Double?
    @State private var target: Double = 0
    @State private var width: CGFloat = 0
    /// Which way a plain drag is going, decided on its first ~10 pt.
    @State private var sideways: Bool?
    /// Bumped when a hold turns into a seek, for the light tap.
    @State private var holds = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay {
                if let start {
                    SwipeSeekPill(delta: VideoPlayerControls.seekDeltaLabel(from: start, to: target),
                                  position: VideoPlayerControls.seekPositionLabel(target, duration: duration))
                        .transition(.opacity)
                }
            }
            .animation(Motion.fade, value: start == nil)
            .sensoryFeedback(.impact(weight: .light), trigger: holds)
            .modifier(SwipeSeekGesture(mode: player == nil ? .off : mode, plain: plainDrag,
                                       sideways: HoldSlideHandlers(began: begin, slid: slide, ended: finish),
                                       hold: HoldSlideHandlers(began: holdBegan, slid: slide, ended: finish)))
    }

    /// Rule 1: a drag that turns out sideways seeks. Up and down are left to
    /// whoever else watches the drag (close, notes, the Reels pager).
    private var plainDrag: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let t = value.translation
                if sideways == nil { sideways = abs(t.width) > abs(t.height) }
                guard sideways == true else { return }
                if start == nil { begin() }
                slide(t.width)
            }
            .onEnded { _ in
                defer { sideways = nil }
                if sideways == true { finish() }
            }
    }

    /// Rule 2: rest the finger, feel the tap, then slide.
    private func holdBegan() {
        begin()
        holds += 1
    }

    private var duration: Double? {
        guard let length = player?.currentItem?.duration, length.isValid, !length.isIndefinite else { return nil }
        let seconds = CMTimeGetSeconds(length)
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    private func begin() {
        guard let player else { return }
        let now = CMTimeGetSeconds(player.currentTime())
        start = now.isFinite ? now : 0
        target = start ?? 0
        onActivity?()
    }

    /// Follows the finger with quick, loose seeks; each new one cancels the
    /// last, so a fast slide does not queue them up.
    private func slide(_ dx: CGFloat) {
        guard let start, let player else { return }
        target = VideoPlayerControls.swipeSeekTarget(start: start, dx: dx, width: width, duration: duration)
        let loose = CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: loose, toleranceAfter: loose)
        onActivity?()
    }

    /// Lands exactly where the pill said.
    private func finish() {
        guard start != nil, let player else { return }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        start = nil
        onActivity?()
    }
}

/// Attaches the drag the mode asks for, or none. A plain drag runs
/// alongside the others on the view (vertical close, the Reels pager).
private struct SwipeSeekGesture<Plain: Gesture>: ViewModifier {
    let mode: VideoPlayerControls.SwipeSeekMode
    let plain: Plain
    let sideways: HoldSlideHandlers
    let hold: HoldSlideHandlers

    func body(content: Content) -> some View {
        switch mode {
        case .plain: plainSwipe(content)
        case .holdThenSlide: holdThenSlide(content)
        case .off: content
        }
    }

    /// On iOS 18 a SwiftUI drag, even attached alongside, stopped the Reels
    /// pager's swipe up (sim harness, 2026-12-05): there a pan that gives up
    /// on any drag that starts up or down does the seeking instead.
    @ViewBuilder
    private func plainSwipe(_ content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.gesture(SidewaysPanRecognizer(handlers: sideways))
        } else {
            content.simultaneousGesture(plain)
        }
        #else
        content.simultaneousGesture(plain)
        #endif
    }

    /// The system's own long press, not SwiftUI's: a SwiftUI hold on a page
    /// stopped the pager's swipe and every tap on the clip, even attached
    /// alongside (sim harness, 2026-12-05). This one lets a quick swipe or a
    /// tap through, and once it holds the finger the page stays put. Where
    /// SwiftUI cannot host the system recognizer (iOS 17, macOS before 26),
    /// the skip buttons stay the way to jump.
    @ViewBuilder
    private func holdThenSlide(_ content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.gesture(HoldSlideRecognizer(handlers: hold))
        } else {
            content
        }
        #else
        if #available(macOS 26.0, *) {
            content.gesture(HoldSlideRecognizer(handlers: hold))
        } else {
            content
        }
        #endif
    }
}

/// What a press-and-slide or a sideways pan reports.
struct HoldSlideHandlers {
    let began: () -> Void
    /// How far the finger has gone sideways since the hold.
    let slid: (CGFloat) -> Void
    let ended: () -> Void
}

#if os(iOS)
@available(iOS 18.0, *)
private struct HoldSlideRecognizer: UIGestureRecognizerRepresentable {
    let handlers: HoldSlideHandlers

    final class Coordinator { var startX: CGFloat = 0 }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = VideoPlayerControls.swipeSeekHold
        press.allowableMovement = 10
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let x = context.converter.localLocation.x
        switch press.state {
        case .began:
            context.coordinator.startX = x
            handlers.began()
        case .changed: handlers.slid(x - context.coordinator.startX)
        case .ended, .cancelled, .failed: handlers.ended()
        default: break
        }
    }
}

/// A pan that only ever starts sideways: a drag that sets off up or down
/// fails it at once, so the pager or the swipe to close gets it whole.
private final class SidewaysPan: UIPanGestureRecognizer {
    private var origin: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if origin == nil { origin = touches.first?.location(in: view) }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible, let origin, let point = touches.first?.location(in: view) {
            let dx = point.x - origin.x, dy = point.y - origin.y
            if hypot(dx, dy) >= 10, abs(dy) >= abs(dx) {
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
private struct SidewaysPanRecognizer: UIGestureRecognizerRepresentable {
    let handlers: HoldSlideHandlers

    func makeUIGestureRecognizer(context: Context) -> SidewaysPan {
        let pan = SidewaysPan()
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: SidewaysPan, context: Context) {
        switch pan.state {
        case .began:
            handlers.began()
            handlers.slid(pan.translation(in: pan.view).x)
        case .changed: handlers.slid(pan.translation(in: pan.view).x)
        case .ended, .cancelled, .failed: handlers.ended()
        default: break
        }
    }
}
#else
@available(macOS 26.0, *)
private struct HoldSlideRecognizer: NSGestureRecognizerRepresentable {
    let handlers: HoldSlideHandlers

    final class Coordinator { var startX: CGFloat = 0 }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeNSGestureRecognizer(context: Context) -> NSPressGestureRecognizer {
        let press = NSPressGestureRecognizer()
        press.minimumPressDuration = VideoPlayerControls.swipeSeekHold
        press.allowableMovement = 10
        return press
    }

    func handleNSGestureRecognizerAction(_ press: NSPressGestureRecognizer, context: Context) {
        let x = context.converter.localLocation.x
        switch press.state {
        case .began:
            context.coordinator.startX = x
            handlers.began()
        case .changed: handlers.slid(x - context.coordinator.startX)
        case .ended, .cancelled, .failed: handlers.ended()
        default: break
        }
    }
}
#endif

/// "+0:12" over "0:42 / 1:03", in the middle of the clip.
private struct SwipeSeekPill: View {
    let delta: String
    let position: String

    var body: some View {
        VStack(spacing: 2) {
            Text(delta)
                .font(.appSystem(size: 22, weight: .semibold).monospacedDigit())
            Text(position)
                .font(.appSystem(size: 13, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.8))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.black.opacity(0.6), in: Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Swipe to seek on a big clip; see `VideoSwipeSeek`.
    func videoSwipeSeek(player: AVPlayer?, mode: VideoPlayerControls.SwipeSeekMode,
                        onActivity: (() -> Void)? = nil) -> some View {
        modifier(VideoSwipeSeek(player: player, mode: mode, onActivity: onActivity))
    }
}

extension EnvironmentValues {
    /// The clip sits on a page that turns sideways (the viewers' pagers), so
    /// seeking needs a hold first.
    @Entry var videoCanPage = false
    /// The clip is zoomed in: a drag pans, it does not seek.
    @Entry var videoZoomed = false
}
