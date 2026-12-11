import Foundation

/// The after-Send clear for the DM and group message boxes.
///
/// Tapping Send while the iOS keyboard holds an uncommitted word (an inline
/// prediction or an autocorrect suggestion) makes UIKit commit it right after
/// the box is cleared, which writes the sent text back into it: the message
/// went, but the box looks unsent and Send is live again. So the box is
/// cleared once more on the next main-loop turn, after that commit has
/// landed, unless what it holds then is new typing.
///
/// Pure Foundation so MediaLogicTests can test the rule.
enum ChatComposerClear {
    /// Whether `box`, read a turn after Send, is the keyboard's late commit
    /// of `sent` (so it goes) rather than something typed since (so it stays).
    static func isLeftover(_ box: String, sent: String) -> Bool {
        let leftover = box.trimmingCharacters(in: .whitespacesAndNewlines)
        return !leftover.isEmpty && sent.contains(leftover)
    }

    /// Call right after the box was emptied for Send. `read` gives the box's
    /// text, `clear` empties it (and anything that goes with it, such as the
    /// picked @Names). iOS only: the Mac keyboard has no late commit.
    static func afterSend(sent: String, read: @escaping () -> String, clear: @escaping () -> Void) {
        #if os(iOS)
        DispatchQueue.main.async {
            if isLeftover(read(), sent: sent) { clear() }
        }
        #endif
    }
}
