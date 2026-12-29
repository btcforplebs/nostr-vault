import Foundation

/// Counts the wallet links that went away on this device (disconnected,
/// replaced, or the app reset), so a payment knows that the one it started
/// with is gone, even when the same link was connected again at once.
/// Pure, so MediaLogicTests runs it as it is.
struct NWCLinkTurn: Equatable {
    private var count = 0

    /// The saved link was `old` and is `new` now. True when `old` went away:
    /// not for the first link, nor for the same one saved again.
    mutating func saved(old: String, new: String) -> Bool {
        let old = old.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !old.isEmpty, old != new else { return false }
        if let was = FipswcLink.parse(old), was == FipswcLink.parse(new) { return false }
        count += 1
        return true
    }

    /// What a payment does when its socket is up.
    enum Step: Equatable {
        case send
        /// Its wallet was disconnected and nothing went out: nothing was paid.
        case endNotSent
        /// Its wallet was disconnected after the request went out: no second
        /// copy, and it may still be paid.
        case endMayStillPay
    }

    static func onConnected(linkGone: Bool, requestSent: Bool) -> Step {
        guard linkGone else { return .send }
        return requestSent ? .endMayStillPay : .endNotSent
    }
}
