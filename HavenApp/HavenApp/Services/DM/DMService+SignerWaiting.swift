import Foundation
import Combine

/// Messages the signer has not opened yet, and when it is asked again.
extension DMService {
    /// The probe got an answer, so the signer is back: send every waiting
    /// wrap to it again.
    func signerAnswered(_ id: String) {
        guard signerGate.answered(id) else { return }
        signerRetryAttempt = 0
        releaseWaitingForSigner()
    }

    /// No answer (offline, not connected, timed out) is worth asking again on
    /// a timer. A refusal or a signer error is not: asking again unasked
    /// would put the same request in front of the person every few minutes.
    /// Those wait for Retry, a refresh or the next foreground.
    static func signerMayAnswerLater(_ error: Error) -> Bool {
        switch error as? NIP46Error {
        case .timeout?, .offline?, .notConnected?: return true
        default: return false
        }
    }

    // MARK: - Messages waiting for the signer

    func waitForSigner(_ event: NostrEvent, autoRetry: Bool) {
        // Out of the dedup set, so the relay's copy (on a refresh) or a retry
        // can bring it back in.
        seenGiftWrapIds.remove(event.id)
        signerWaiting[event.id] = event
        waitingForSignerCount = signerWaiting.count
        if autoRetry { scheduleSignerRetry() }
    }

    /// 10 s, 30 s, 1.5 min, then every 3 min, at most `maxSignerRetries`
    /// rounds (about 20 minutes). After that, Retry, a refresh or the next
    /// foreground asks again.
    static func signerRetryDelay(attempt: Int) -> TimeInterval {
        [10, 30, 90, 180][min(attempt, 3)]
    }

    private func scheduleSignerRetry() {
        guard signerRetryTask == nil, !signerWaiting.isEmpty,
              signerRetryAttempt < Self.maxSignerRetries else { return }
        let delay = Self.signerRetryDelay(attempt: signerRetryAttempt)
        signerRetryAttempt += 1
        signerRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.signerRetryTask = nil
            self.retryWaitingForSigner(userAsked: false)
        }
    }

    /// Sends every waiting message back through the queue. A success clears
    /// it; a failure puts it back in `signerWaiting` and schedules the next try.
    /// `userAsked`: the inbox's Retry. Only then do refused wraps go back to
    /// the signer; an automatic round (a refresh, the next foreground, the
    /// backoff timer) leaves them waiting, and with a bunker asks nothing at
    /// all while the app is not in front (signer audit item 5).
    func retryWaitingForSigner(userAsked: Bool = true) {
        guard !signerWaiting.isEmpty else { return }
        if userAsked {
            refusedWraps.userAskedAgain()
        } else if !mayAskActiveSigner {
            // Not in front: the next didBecomeActive asks (resumeSignerWorkInFront).
            signerWorkHeld = true
            return
        }
        // Asked for (Retry, refresh): once the automatic rounds are used up,
        // this allows one more, so a signer that comes back still gets asked.
        if signerRetryTask == nil { signerRetryAttempt = min(signerRetryAttempt, Self.maxSignerRetries - 1) }
        // Parked after a timeout: ask about the newest wrap only. Its answer
        // releases the rest; no answer parks them all for the next round.
        // The probe is a wrap the signer may be asked about: a refused one
        // would wait unasked and hold the whole queue behind it.
        if signerGate.parked,
           let newest = signerWaiting.values
               .filter({ userAsked || !refusedWraps.isRefused($0.id) })
               .max(by: { $0.created_at < $1.created_at }) {
            signerGate.probe(newest.id)
            signerWaiting.removeValue(forKey: newest.id)
            waitingForSignerCount = signerWaiting.count
            handleIncomingGiftWrap(newest)
            return
        }
        releaseWaitingForSigner()
    }

    private func releaseWaitingForSigner() {
        let waiting = Array(signerWaiting.values)
        signerWaiting.removeAll()
        waitingForSignerCount = 0
        for event in waiting {
            handleIncomingGiftWrap(event)
        }
    }

    func clearSignerWaiting() {
        signerRetryTask?.cancel()
        signerRetryTask = nil
        signerRetryAttempt = 0
        signerGate.reset()
        refusedWraps.reset()
        signerWaiting.removeAll()
        waitingForSignerCount = 0
    }
}
