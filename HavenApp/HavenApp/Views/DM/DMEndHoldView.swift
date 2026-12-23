import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Whether the reader is at the end of the chat, the newest message seen and
/// the keyboard's last move. A plain class in `@State`: the bottom marker
/// writes it on every scroll frame, and that must not re-render the list.
final class DMFollowTracker {
    var hold = DMEndHold()
    var newestID: String?
    private var keyboard: (move: KeyboardMove, at: TimeInterval)?

    var isNearBottom: Bool { hold.isAtEnd }

    func keyboardMoves(_ move: KeyboardMove) {
        keyboard = (move, ProcessInfo.processInfo.systemUptime)
    }

    /// The keyboard's own timing while it is what changes the chat's height;
    /// nil for anything else (a taller message box), which has no travel.
    var resizeAnimation: Animation? {
        guard let keyboard, ProcessInfo.processInfo.systemUptime - keyboard.at < 0.25 else { return nil }
        return keyboard.move.animation
    }
}

/// Keeps the newest message above the keyboard when the reader is at the end
/// of the chat (`DMEndHold`), on the keyboard's own timing.
struct DMEndHoldModifier: ViewModifier {
    let height: CGFloat
    let tracker: DMFollowTracker
    let toEnd: () -> Void

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
                tracker.keyboardMoves(KeyboardMove($0))
            }
            #endif
            .onChange(of: height, initial: true) { _, height in
                guard tracker.hold.resized(to: height) else { return }
                withAnimation(tracker.resizeAnimation) { toEnd() }
            }
    }
}
