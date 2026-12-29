import Combine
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

/// What to do as a live feed's socket goes up and down: ask on every open,
/// and dial again after a drop, waiting longer each time (2 s up to a minute).
/// A line that held for a minute starts the waits over.
struct SocketRedial {
    enum Step: Equatable { case none, ask, redial(after: TimeInterval) }

    static let longestWait: TimeInterval = 60
    private var dialed = false
    private var openedAt: TimeInterval?
    private var drops = 0

    mutating func next(_ state: WebSocketClient.ConnectionState, now: TimeInterval) -> Step {
        switch state {
        case .connecting:
            dialed = true
            return .none
        case .connected:
            dialed = true
            guard openedAt == nil else { return .none }
            openedAt = now
            return .ask
        case .disconnected, .error:
            // Before the first dial, our own redial closing the old socket, a
            // second report of the same drop, or a relay the owner blocked.
            guard dialed else { return .none }
            dialed = false
            if let openedAt, now - openedAt >= Self.longestWait { drops = 0 }
            openedAt = nil
            drops += 1
            return .redial(after: min(Self.longestWait, pow(2, Double(min(drops, 6)))))
        }
    }
}

extension WebSocketClient {
    /// Dials `url` and keeps it: `ask` runs on every open (send the REQ
    /// there), and a dropped line is dialled again while `wanted()`.
    func keepOpen(_ url: URL, wanted: @escaping () -> Bool, ask: @escaping (WebSocketClient) -> Void) -> AnyCancellable {
        var redial = SocketRedial()
        let watch = $connectionState.receive(on: DispatchQueue.main).sink { [weak self] state in
            guard let self else { return }
            switch redial.next(state, now: ProcessInfo.processInfo.systemUptime) {
            case .none: break
            case .ask: ask(self)
            case .redial(let wait):
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, wanted() else { return }
                    self.connect(url: url)
                }
            }
        }
        connect(url: url)
        return watch
    }
}
