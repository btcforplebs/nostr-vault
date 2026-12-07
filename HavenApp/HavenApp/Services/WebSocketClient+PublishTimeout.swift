import Foundation

/// A post's wait for the relay's OK (`NostrService.broadcastRawEvent`).
///
/// The cap is 10 s. A paid relay (nostr.land) refuses the EVENT until we
/// sign in (NIP-42), and a bunker can take well over 10 s to sign the 22242:
/// the old fixed timer reported "timeout" and disconnected, which dropped
/// the late signature and lost the post (RESEARCH/NV_NIP42_AUTH_REQUIRED_2026_12_07.md).
/// While this socket is signing in to send the EVENT again, or waiting for
/// the resent EVENT's OK, the timer holds, up to `holdCap` (the NIP-46 sign
/// call's own 90 s limit, plus the resend).
extension WebSocketClient {
    enum PublishTimeout {
        static let wait: TimeInterval = 10
        static let step: TimeInterval = 2
        static let holdCap: TimeInterval = 95
    }

    /// Calls `onTimeout` on the main queue `wait` seconds from now, unless
    /// `isDone()` by then. While this socket is signing in for `eventId`, or
    /// waits for its resent OK (`holdsPublishForSignIn`), checks again every
    /// `step` until `cap`. A relay that refused but never sent AUTH ends at `wait`.
    func schedulePublishTimeout(eventId: String?,
                                wait: TimeInterval = PublishTimeout.wait,
                                step: TimeInterval = PublishTimeout.step,
                                cap: TimeInterval = PublishTimeout.holdCap,
                                isDone: @escaping () -> Bool,
                                onTimeout: @escaping () -> Void) {
        let start = Date()
        func check(after delay: TimeInterval) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard !isDone() else { return }
                if let self, let eventId, self.holdsPublishForSignIn(eventId),
                   Date().timeIntervalSince(start) + step <= cap {
                    check(after: step)
                    return
                }
                onTimeout()
            }
        }
        check(after: wait)
    }
}
