import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The signs being retried (SignerRetry), for the pill and the composer, and
/// the nudge that asks again at once when the person comes back to the app.
extension NIP46Service {
    /// Recomputes `isRetryingSign` (published for the pill and composer).
    func refreshSignerRetrying() {
        let now = signerRetries.contains { $0.retrying && !$0.cancelled }
        if isRetryingSign != now { isRetryingSign = now }
    }

    func beginSignerRetry(_ retry: SignerRetry) {
        signerRetries.append(retry)
        Self.startRetryNudges()
    }

    func endSignerRetry(_ retry: SignerRetry) {
        signerRetries.removeAll { $0 === retry }
        refreshSignerRetrying()
    }

    /// Stop every sign being asked again. Late answers are dropped and the
    /// screens that asked hear `NIP46Error.cancelled`.
    func cancelSignerRetries() {
        let retries = signerRetries
        retries.forEach { $0.cancel() }
        refreshSignerRetrying()
        RelayProcessManager.shared.addLog("NIP-46: you stopped waiting for your signer (\(retries.count) request(s))", level: "INFO")
    }

    /// Coming back to the app is when a phone signer is most likely awake
    /// again: ask now instead of waiting out the backoff.
    func nudgeSignerRetries() {
        signerRetries.forEach { $0.nudge() }
    }

    private static var nudgeObserver: NSObjectProtocol?

    private static func startRetryNudges() {
        guard nudgeObserver == nil else { return }
        #if os(iOS)
        let name = UIApplication.didBecomeActiveNotification
        #else
        let name = NSApplication.didBecomeActiveNotification
        #endif
        nudgeObserver = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor in NIP46Service.shared.nudgeSignerRetries() }
        }
    }
}
