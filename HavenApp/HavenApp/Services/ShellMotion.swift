import SwiftUI

/// How the shell's own pieces open, close and slide: the dock's hold menu,
/// the Post fan, Your space, the iPad note column, the account bubble.
///
/// All on the engine's spring, both ways, so a second tap in the middle of a
/// move turns it round from where it is with the speed it has. Under Reduce
/// Motion nothing travels or grows: things are in place at once and fade.
enum ShellMotion {
    /// Something opening or closing.
    static var open: Animation { open(reduced: Motion.isReduced) }

    static func open(reduced: Bool) -> Animation { reduced ? Motion.fade : Motion.tapOpen }

    /// Something changing width or place. Nil under Reduce Motion: it is
    /// there at once.
    static var travel: Animation? { travel(reduced: Motion.isReduced) }

    static func travel(reduced: Bool) -> Animation? { reduced ? nil : Motion.tapOpen }

    /// The size a piece starts from, or presses to; its own under Reduce Motion.
    static func scale(_ size: CGFloat, reduced: Bool = Motion.isReduced) -> CGFloat { reduced ? 1 : size }

    /// Grows out of `anchor` and back into it.
    static func grow(from size: CGFloat, anchor: UnitPoint) -> AnyTransition {
        Motion.isReduced ? .opacity : .scale(scale: size, anchor: anchor).combined(with: .opacity)
    }

    /// Slides in from `edge` and back out over it.
    static func slide(from edge: Edge) -> AnyTransition {
        Motion.isReduced ? .opacity : .move(edge: edge)
    }

    /// For pieces coming and going inside a `travel` move: under Reduce
    /// Motion that move has no animation, so the fade brings its own.
    static func inTravel(_ transition: AnyTransition = .opacity) -> AnyTransition {
        Motion.isReduced ? .opacity.animation(Motion.fade) : transition
    }
}

/// Whether a move starts while the one before it still runs. A staggered move
/// asks: turned round in the middle, its parts must all turn now, not each
/// after its own wait.
struct TurnClock {
    private var restsAt = -Double.infinity

    /// A move of `length` seconds starts. True when it turns one round.
    mutating func starts(at now: Double, length: Double) -> Bool {
        defer { restsAt = now + length }
        return now < restsAt
    }
}
