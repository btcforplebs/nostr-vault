#if os(iOS)
import SwiftUI
import UIKit

/// Tells `FloatingButtonRow` about the keyboard, with the keyboard's own
/// timing. The one listener for the dock and the floating buttons, so they
/// change in one move.
@MainActor
final class PageKeyboardWatch {
    private var observers: [NSObjectProtocol] = []

    init(_ change: @escaping @MainActor (KeyboardMove, _ shows: Bool, _ onPage: Bool) -> Void) {
        let center = NotificationCenter.default
        observers = [(UIResponder.keyboardWillShowNotification, true),
                     (UIResponder.keyboardWillHideNotification, false)].map { name, shows in
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    change(KeyboardMove(note), shows, shows && Self.isForPage(note))
                }
            }
        }
    }

    /// Whether the text box being typed in is on the page under the dock.
    /// Sheets, covers and alerts are not inside the root's view.
    private static func isForPage(_ note: Notification) -> Bool {
        if (note.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? NSNumber)?.boolValue == false { return false }
        UIResponder.typing = nil
        UIApplication.shared.sendAction(#selector(UIResponder.reportTyping), to: nil, from: nil, for: nil)
        if let view = UIResponder.typing as? UIView, let window = view.window {
            guard window.windowLevel == .normal, let root = window.rootViewController?.viewIfLoaded else { return false }
            return view.isDescendant(of: root)
        }
        // Nothing says who has it: the page does, unless something is over it.
        let roots = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first { $0.windowLevel == .normal }?.rootViewController }
        return !roots.contains { $0.presentedViewController != nil }
    }
}

private extension UIResponder {
    static weak var typing: UIResponder?
    @objc func reportTyping() { UIResponder.typing = self }
}
#endif
