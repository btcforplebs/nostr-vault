import SwiftUI

/// How the app's own pieces open, close and slide: Your space's fold, the
/// iPad note column, the account bubble, then the badges, small menus, voice
/// rooms and setup. What opens under a finger is quicker: `MenuMotion`.
///
/// All on the engine's spring, both ways, so a second tap in the middle of a
/// move turns it round from where it is with the speed it has. Under Reduce
/// Motion nothing travels or grows: things are in place at once and fade.
/// `Motion` has the rest: `moving`, `entrance`, `away`, `scale` and `travel`.
enum ShellMotion {
    /// Something opening or closing.
    static var open: Animation { open(reduced: Motion.isReduced) }

    static func open(reduced: Bool) -> Animation { reduced ? Motion.fade : Motion.tapOpen }

    /// Something changing width or place. Nil under Reduce Motion: it is
    /// there at once.
    static var travel: Animation? { travel(reduced: Motion.isReduced) }

    static func travel(reduced: Bool) -> Animation? { Motion.moving(Motion.tapOpen, reduced: reduced) }

    /// Grows out of `anchor` and back into it.
    static func grow(from size: CGFloat, anchor: UnitPoint) -> AnyTransition {
        Motion.isReduced ? .opacity : .scale(scale: size, anchor: anchor).combined(with: .opacity)
    }

    /// Slides in from `edge` and back out over it.
    static func slide(from edge: Edge) -> AnyTransition {
        Motion.isReduced ? .opacity : .move(edge: edge)
    }
}

/// The menus that open under a finger: the dock's swipe-up menus and the Post
/// fan, plus Your space's panels. Quicker than the engine's spring, which is
/// timed for a whole post opening and made these feel late (Logen 2026-12-23).
/// The speeds are 3.5.2's. Under Reduce Motion they fade in place.
enum MenuMotion {
    /// A dock menu growing out of its tab, and going again.
    static func menu(open: Bool, reduced: Bool = Motion.isReduced) -> Animation {
        if reduced { return Motion.fade }
        return open ? .spring(response: 0.22, dampingFraction: 0.84) : .easeOut(duration: 0.14)
    }

    /// One kind of the Post fan blooming out, and folding back.
    static func fan(open: Bool, reduced: Bool = Motion.isReduced) -> Animation {
        if reduced { return Motion.fade }
        return open ? .spring(response: 0.3, dampingFraction: 0.78) : .easeIn(duration: 0.16)
    }

    /// The Post button's + turning into a ×, and back.
    static func glyph(reduced: Bool = Motion.isReduced) -> Animation {
        reduced ? Motion.fade : .spring(response: 0.26, dampingFraction: 0.82)
    }

    /// The tab under the finger, pressed or with its menu up.
    static func press(reduced: Bool = Motion.isReduced) -> Animation {
        reduced ? Motion.control : .spring(response: 0.2, dampingFraction: 0.7)
    }

    /// The row the finger is on, in a dock menu.
    static func row(reduced: Bool = Motion.isReduced) -> Animation {
        reduced ? Motion.control : .spring(response: 0.16, dampingFraction: 0.7)
    }

    /// The kind the finger points at, in the Post fan.
    static func kind(reduced: Bool = Motion.isReduced) -> Animation {
        reduced ? Motion.control : .spring(response: 0.18, dampingFraction: 0.75)
    }

    /// Your space's panels opening, moving, hiding and being edited. Nil
    /// under Reduce Motion: in place at once.
    static func panel(reduced: Bool = Motion.isReduced) -> Animation? {
        Motion.moving(.easeInOut(duration: 0.2), reduced: reduced)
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
