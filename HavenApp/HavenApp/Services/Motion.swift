import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The app's motion vocabulary.
///
/// Before this existed, the codebase carried **40+ distinct hand-written
/// curves** across ~400 animation call sites — `.easeInOut(duration: 0.15)`
/// next to `.easeInOut(duration: 0.2)` next to `.easeInOut(duration: 0.25)`,
/// eight different `.spring(response:dampingFraction:)` pairs, and a bare
/// `.spring()` in a few places. Every surface eased at its own speed, which is
/// why the app read as several apps stitched together rather than one.
///
/// The tokens below are named for **what the motion means**, not for the curve.
/// Pick by role and the timing follows:
///
/// | Token          | Use it for                                              |
/// |----------------|---------------------------------------------------------|
/// | `control`      | hover, press, selected state on a button or chip         |
/// | `toggle`       | switching a discrete mode: tab, view mode, filter        |
/// | `fade`         | content cross-fading in place                            |
/// | `media`        | an image or thumbnail arriving from cache or network     |
/// | `pick`         | choosing an item in a grid or viewer                     |
/// | `pop`          | tap feedback on like / repost / zap                      |
/// | `panel`        | expanding or collapsing a region                         |
/// | `chrome`       | scroll-driven toolbars and bars showing/hiding           |
/// | `bannerIn/Out` | a notification banner arriving and leaving               |
/// | `ambientPulse` | a decorative loop that runs while a state holds          |
/// | `shimmer`      | a skeleton placeholder breathing while content loads     |
/// | `scrollJump`   | a programmatic `scrollTo`                                |
/// | `tapOpen`      | a feed post opening in place, list and all               |
/// | `snapBack`     | a drag returning to rest                                 |
/// | `dismiss`      | a gesture-driven dismissal                               |
///
/// ## Reduce Motion
///
/// The app previously had **no** Reduce Motion support at all: not one call
/// site consulted the setting. Every token here does. Under Reduce Motion:
///
/// - springs collapse to a plain fade of similar length, so nothing overshoots,
///   bounces, or springs back past its resting position;
/// - ambient loops (`ambientPulse`, `shimmer`) return `nil`, so a pulsing dot
///   simply stops instead of animating forever in the corner of someone's eye;
/// - `pillTransition` drops both the slide and the scale, cross-fading in place.
///
/// The setting is read at the moment an animation is created rather than
/// observed, so toggling it mid-session takes effect on the next animation
/// rather than retroactively. That is deliberate: it keeps these tokens usable
/// from non-`View` code (`VaultDataProcessing`, `PendingPostManager`) where
/// there is no `@Environment` to read.
enum Motion {

    // MARK: - Reduce Motion

    /// Whether the system is currently asking for reduced motion.
    static var isReduced: Bool {
        #if os(macOS)
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        return UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// A spring, or — when motion is reduced — a fade that lasts about as long.
    ///
    /// `response` is roughly the spring's period, so it doubles as a sensible
    /// duration for the fade that replaces it.
    ///
    /// `custom` is the escape hatch for a surface with a genuinely different
    /// tempo — the setup wizard's deliberately slower entrances. Reach for a
    /// named token first; a `custom` call in ordinary UI code is a sign the
    /// vocabulary is missing a word.
    static func custom(response: Double, dampingFraction: Double) -> Animation {
        spring(response, dampingFraction)
    }

    private static func spring(_ response: Double, _ damping: Double) -> Animation {
        isReduced
            ? .easeInOut(duration: response)
            : .spring(response: response, dampingFraction: damping)
    }

    // MARK: - What moves

    /// For something that changes place, width or height. Nil under Reduce
    /// Motion: it is there at once, instead of easing over the same distance.
    static func moving(_ animation: Animation, reduced: Bool = isReduced) -> Animation? {
        reduced ? nil : animation
    }

    /// One piece of a screen that comes in piece by piece. Under Reduce
    /// Motion they all fade in together.
    static func entrance(_ animation: Animation, after delay: Double, reduced: Bool = isReduced) -> Animation {
        reduced ? fade : animation.delay(delay)
    }

    /// How far off its place a piece starts; on it under Reduce Motion.
    static func away(_ distance: CGFloat, reduced: Bool = isReduced) -> CGFloat { reduced ? 0 : distance }

    /// The size a piece starts from or grows to; its own under Reduce Motion.
    static func scale(_ size: CGFloat, reduced: Bool = isReduced) -> CGFloat { reduced ? 1 : size }

    /// A slide or zoom in and out. Under Reduce Motion it fades in place, on
    /// its own animation: a `moving` around it has none.
    static func travel(_ transition: AnyTransition) -> AnyTransition {
        isReduced ? .opacity.animation(fade) : transition
    }

    /// A card that comes up from the bottom edge, and leaves the same way.
    static var cardRise: AnyTransition { travel(.move(edge: .bottom).combined(with: .opacity)) }

    // MARK: - Discrete state

    /// Hover, press, and selected state on a control.
    ///
    /// Fast enough to feel attached to the pointer or finger. Anything slower
    /// than ~0.15s reads as lag rather than as a transition.
    static var control: Animation { .easeInOut(duration: 0.14) }

    /// Switching a discrete mode — a tab, a view mode, a filter.
    ///
    /// Consolidates the old 0.15 / 0.2 / 0.25 spread. One speed, so switching
    /// tabs in the menu bar feels the same as switching view modes in the vault.
    static var toggle: Animation { .easeInOut(duration: 0.18) }

    // MARK: - Content

    /// Content cross-fading in place.
    ///
    /// Consolidates the old 0.2 / 0.25 / 0.3 easeInOut spread.
    static var fade: Animation { .easeInOut(duration: 0.22) }

    /// An image or thumbnail arriving.
    ///
    /// Deliberately `easeOut`, not the `easeIn` this used to be. An `easeIn`
    /// fade starts slow, so a picture that has already finished decoding still
    /// *looks* late — the exact opposite of what a media-heavy feed wants.
    /// `easeOut` puts most of the opacity change up front: the image is legible
    /// almost immediately and only the last few percent are animated.
    static var media: Animation { .easeOut(duration: 0.18) }

    /// Choosing an item in a grid or a media viewer.
    static var pick: Animation { spring(0.26, 0.8) }

    /// A control opening out of its icon, or folding back into it — the
    /// Vault's search bar. Slower than `pick`: it crosses the whole bar.
    static var expand: Animation { spring(0.38, 0.84) }

    // MARK: - Feedback

    /// Tap feedback on like / repost / zap.
    ///
    /// The one place a little bounce is earned — it is the app's confirmation
    /// that a signed event went out. Damping stays low enough to read as a pop.
    static var pop: Animation { spring(0.28, 0.62) }

    /// The scale a `pop`-driven icon pulses to before returning to rest.
    static var pulseScale: CGFloat { 1.12 }

    /// Pops an icon to `pulseScale` and back via `pop`, for a caller that owns
    /// the *tap*, not the resulting state — a like that arrives from backfill
    /// or another client must not replay this.
    ///
    /// The hold before reset matches `pop`'s spring response, so the reset
    /// doesn't cut the outward spring off before it arrives at `pulseScale`.
    /// `nil` under Reduce Motion, same as the rest of this vocabulary — the
    /// icon's fill and color already carry the meaning.
    /// The confirmation burst for a zap landing — a small shockwave and
    /// spark scatter anchored to the bolt button, distinct from `pop`
    /// (the icon's own tap feedback). This is the payment's arrival.
    static var zapBurst: Animation { spring(0.46, 0.72) }

    static func firePulse(_ flag: Binding<Bool>) {
        guard !isReduced else { return }
        flag.wrappedValue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            flag.wrappedValue = false
        }
    }

    /// The Dashboard's zaps pill, once, when its numbers first show: the sides
    /// fill and the bolt slides from the middle, about half a second.
    static var pillFill: Animation { .timingCurve(0.3, 0.9, 0.3, 1, duration: 0.55).delay(0.1) }

    /// Sets `flag` on `pillFill`; under Reduce Motion it is set at once, so the
    /// pill is already drawn.
    static func fill(_ flag: Binding<Bool>) {
        guard !isReduced else { flag.wrappedValue = true; return }
        withAnimation(pillFill) { flag.wrappedValue = true }
    }

    // MARK: - Structure

    /// Expanding or collapsing a region: a thread, a details panel, a sheet's
    /// internal steps.
    ///
    /// Consolidates the old 0.35 / 0.4 / 0.45 / 0.5 response spread, all of
    /// which were doing the same job at four different speeds.
    static var panel: Animation { spring(0.42, 0.82) }

    /// Scroll-driven chrome: toolbars and bars that hide as the feed scrolls.
    ///
    /// Damping is high (0.86, up from the old 0.75) on purpose. A bar that
    /// tracks your thumb and then overshoots its resting position reads as
    /// sloppy, because your thumb has already stopped moving and the bar has
    /// not. High damping makes it settle exactly where the gesture left it.
    static var chrome: Animation { spring(0.38, 0.86) }

    /// A programmatic jump: `scrollTo` a note, or back to the top of a feed.
    ///
    /// Damping is 0.9 — effectively critically damped — because a spring that
    /// overshoots at the *end* of a scroll looks like the list bounced off a
    /// wall it did not hit. Over the long distances these jumps cover, that
    /// overshoot is the only part of the motion the eye actually lands on.
    static var scrollJump: Animation { spring(0.45, 0.9) }

    /// A feed post opening in place: the post growing, the one that was
    /// open closing, the rows around them moving and the list scrolling the
    /// post to the landing line, all on this one spring from one frame
    /// (`FeedTapOpen`). Critically damped like `scrollJump`, a little
    /// quicker because it starts under the finger. The feed's other moves run
    /// on it too: folds, new posts dropping in, the jump to the top
    /// (`MotionStage`).
    static var tapOpen: Animation { spring(0.36, 0.92) }

    /// A dragged element returning to rest after a gesture that did not commit.
    static var snapBack: Animation { spring(0.32, 0.72) }

    /// A gesture-driven dismissal — flinging a media viewer away.
    ///
    /// `easeOut` here, unlike `bannerOut`: the finger has already supplied the
    /// acceleration, so the animation's job is to carry that momentum out
    /// rather than to start one of its own.
    static var dismiss: Animation { .easeOut(duration: 0.2) }

    /// A pill the finger hid (its × or a swipe up) leaving, on `dismiss`.
    static func hide(_ change: () -> Void) {
        withAnimation(dismiss, change)
    }

    /// A dragged pill that was not hidden going back to rest, on `snapBack`.
    static func rest(_ offset: Binding<CGFloat>) {
        withAnimation(snapBack) { offset.wrappedValue = 0 }
    }

    /// A region folding or opening in place (the composer's replied-to or
    /// quoted post), on `panel`.
    static func unfold(_ change: () -> Void) {
        withAnimation(panel, change)
    }

    // MARK: - Overlays

    /// A notification banner arriving.
    ///
    /// Damping raised from the old 0.75 to 0.88: a banner that bounces on
    /// arrival draws a second beat of attention after it has already landed,
    /// which is precisely the wrong thing for something that interrupts.
    static var bannerIn: Animation { spring(0.34, 0.88) }

    /// A notification banner leaving.
    ///
    /// `easeIn`, and shorter than the old `easeOut(duration: 0.4)`. An element
    /// on its way out should accelerate away: `easeOut` lingers at the start,
    /// which made every dismissal feel like the banner was reluctant to go.
    static var bannerOut: Animation { .easeIn(duration: 0.24) }

    /// The transition every notification pill in the app shares: drops in from
    /// the top, shrinks away on dismissal.
    ///
    /// This exact `asymmetric` pair was pasted into eight places across four
    /// files. It is one token now, which also means the Reduce Motion variant
    /// only had to be written once — a cross-fade in place, with neither the
    /// slide nor the scale.
    static var pillTransition: AnyTransition {
        isReduced
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: .top).combined(with: .opacity),
                removal: .opacity.combined(with: .scale(scale: 0.8))
              )
    }

    // MARK: - Ambient loops

    /// A decorative loop that runs for as long as a state holds — a pulsing
    /// "relay is live" dot, a breathing zap bolt.
    ///
    /// `nil` under Reduce Motion, which stops the loop outright rather than
    /// merely slowing it. A `repeatForever` animation is the single most
    /// hostile thing on screen for someone who has asked for less movement,
    /// because unlike a transition it never ends.
    static var ambientPulse: Animation? {
        isReduced ? nil : .easeInOut(duration: 1.6).repeatForever(autoreverses: true)
    }

    /// A skeleton placeholder breathing while real content loads. `nil` under
    /// Reduce Motion, for the same reason as `ambientPulse`.
    static var shimmer: Animation? {
        isReduced ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
    }

    // MARK: - Staggering

    /// A token delayed by its position in a group, for revealing a row of
    /// controls one after another.
    ///
    /// The stagger is dropped entirely under Reduce Motion — a cascade is
    /// motion whether or not each individual step is a fade — and it is capped
    /// so a long list never turns into a slow wipe.
    static func staggered(_ animation: Animation, index: Int, step: Double = 0.05, cap: Int = 6) -> Animation {
        guard !isReduced else { return animation }
        return animation.delay(Double(min(index, cap)) * step)
    }
}

/// Press feedback for a solid floating button, such as the Post capsule.
///
/// The default style dims a pressed label to about a quarter opacity in a
/// single frame. On a button floating over the feed, that let the row beneath
/// show through it mid-tap. This keeps the fill solid: the button settles in
/// and darkens slightly, then springs back on release (a fade only, under
/// Reduce Motion).
struct PressScaleButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.isReduced ? pressedScale : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(configuration.isPressed ? Motion.control : Motion.pop, value: configuration.isPressed)
    }
}

/// The frame clock for a canvas that draws its own movement (the relay
/// river). `perSecond` nil is every frame the screen has, for under a finger.
/// Paused, it draws nothing new.
struct MotionClock<Content: View>: View {
    let perSecond: Double?
    let paused: Bool
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: perSecond.map { 1 / $0 }, paused: paused)) { content($0.date) }
    }
}
