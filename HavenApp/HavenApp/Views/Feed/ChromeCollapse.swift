import SwiftUI

/// How far the iPhone chrome (bottom tab bar + feed top bar) is folded away,
/// driven by the finger rather than by a timed animation.
///
/// `progress` follows the scroll 1:1 while the user drags, so a half-drag
/// leaves the bars half-folded and reversing the drag brings them straight
/// back. On release it settles to whichever end is nearer, or to the end a
/// fling is heading for. Both bars read this one value, so they can never
/// drift apart, and settle on the engine's spring. `progress` is where the
/// bars are on screen in the middle of that too (`MoveSpring`), so a finger
/// catches them exactly there.
///
/// `@Observable`, not a `FeedService` property: `progress` changes every
/// frame of a drag, and only the two bars should re-render for it. A
/// `@Published` write would invalidate every view observing `FeedService`.
/// Views that need a yes/no (the feed top bar's layout) read `isFolded`,
/// which only changes at the ends.
@Observable
@MainActor
final class ChromeCollapse {
    static let shared = ChromeCollapse()

    /// 0 = fully shown, 1 = fully folded.
    private(set) var progress: CGFloat = 0

    /// True only once the bars are completely folded; false again the moment
    /// they start coming back, so the top bar's pills can fade in with the
    /// finger rather than appearing after it.
    private(set) var isFolded = false

    /// Scroll distance that folds the bars completely — about one bar height,
    /// so the chrome moves at the same speed as the content under it.
    static let distance: CGFloat = 60

    /// A fling faster than this (points/second) commits to its direction
    /// immediately instead of dragging the bars along with the deceleration.
    static let flingVelocity: CGFloat = 400

    /// The shell has no dock to fold (the iPad landscape rail, the iPhone
    /// Duo's rail): the bars and the screen's Post button stay shown, since
    /// no folded dock would bring a compose button back.
    private(set) var keepsOpen = false

    /// Finger first, then a tap, then automatic, as for any moving object.
    @ObservationIgnored private let stage = MotionStage()
    @ObservationIgnored private var spring = MoveSpring()
    @ObservationIgnored private let ticker: FrameTicking

    /// - Parameter ticker: the screen's own frames unless a test steps them.
    init(ticker: FrameTicking? = nil) {
        let ticker = ticker ?? FrameTicker()
        self.ticker = ticker
        ticker.onFrame = { [weak self] in self?.step(by: $0) }
    }

    /// Where the bars come to rest: `progress` itself unless they are moving.
    var destination: CGFloat { spring.target }

    /// On their way to a resting state someone or something asked for.
    var isSettling: Bool { destination != progress }

    func setKeepsOpen(_ open: Bool) {
        guard open != keepsOpen else { return }
        keepsOpen = open
        if open { track(0) }
    }

    // MARK: - The finger

    /// The finger takes the list, and the bars with it, where they are.
    func grab() {
        stage.dragged()
        track(progress)
    }

    /// The finger let go of the list.
    func release() { stage.finger(down: false) }

    /// Opacity of what the fold hides: gone by 60%.
    static func fadeOut(_ p: CGFloat) -> Double { Double(max(0, 1 - p / 0.6)) }
    /// Opacity of what the fold reveals: starts at 40%. The two curves never
    /// sit at similar strengths, so outgoing and incoming controls do not
    /// read as stacked on top of each other.
    static func fadeIn(_ p: CGFloat) -> Double { Double(max(0, (p - 0.4) / 0.6)) }

    /// Sets progress directly — used while the finger (or its fling) is
    /// driving the scroll.
    func track(_ value: CGFloat) {
        ticker.stop()
        spring.place(at: Self.clamped(value))
        show()
    }

    // MARK: - Coming to rest

    /// Moves to a resting state from where the bars are. A move already
    /// running is turned round, never stacked on.
    func settle(to value: CGFloat) {
        let value = Self.clamped(value)
        guard value != destination else { return }
        spring.aim(at: value, reduced: Motion.isReduced)
        if spring.isMoving { ticker.start() } else { ticker.stop() }
    }

    /// Brings the bars fully back: tab switch, tapping the folded avatar,
    /// account switch.
    func reset() {
        settle(to: 0)
    }

    /// Brings the bars fully back with a tap's own move: a feed post opening
    /// in place (`FeedTapOpen`) runs on this same spring, from this frame.
    func showInCallersAnimation() {
        settle(to: 0)
    }

    /// Brings the bars fully back when the reader didn't ask (the return
    /// pill): waits for a finger on the list to let go.
    func returnUnasked() {
        stage.automatic { [weak self] in self?.settle(to: 0) }
    }

    private func step(by time: Double) {
        spring.step(by: time)
        show()
        if !spring.isMoving { ticker.stop() }
    }

    private func show() {
        let shown = Self.clamped(spring.value)
        if shown != progress { progress = shown }
        let folded = shown >= 1
        if folded != isFolded { isFolded = folded }
    }

    private static func clamped(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
}
