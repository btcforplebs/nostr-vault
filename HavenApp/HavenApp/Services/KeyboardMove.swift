import SwiftUI
#if os(iOS)
import UIKit
#endif

/// How the keyboard is about to move, read from its own notice, so what sits
/// on top of it can move with it instead of jumping ahead.
struct KeyboardMove: Equatable {
    let duration: Double
    /// `UIView.AnimationCurve`'s number. The keyboard sends 7, which has no
    /// public name.
    let curve: Int
    /// How much of the bottom of the screen it will cover.
    let height: CGFloat

    init(duration: Double, curve: Int, height: CGFloat = 0) {
        self.duration = duration
        self.curve = curve
        self.height = max(0, height)
    }

    /// The spring behind curve 7: Core Animation's mass 3, stiffness 1000,
    /// damping 500, which it runs as critically damped. It has its own
    /// length, whatever duration the notice carries.
    static let springResponse = 2 * Double.pi / (1000.0 / 3).squareRoot()

    /// Nil when the keyboard is simply there or gone, with no travel.
    var animation: Animation? {
        guard duration > 0 else { return nil }
        switch curve {
        case 0: return .easeInOut(duration: duration)
        case 1: return .easeIn(duration: duration)
        case 2: return .easeOut(duration: duration)
        case 3: return .linear(duration: duration)
        default: return .spring(response: Self.springResponse, dampingFraction: 1)
        }
    }

    #if os(iOS)
    @MainActor
    init(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let end = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .null
        let screen = (note.object as? UIScreen ?? UIScreen.main).bounds
        let covered = screen.intersection(end)
        self.init(duration: (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0,
                  curve: (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? 7,
                  height: covered.isNull ? 0 : covered.height)
    }
    #endif
}
