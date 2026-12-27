import Foundation
import Combine

/// Messages the signer has not opened yet, gift wraps and NIP-04 alike, and
/// when it is asked again. Each kind has its own line (`DMSignerLine`).
extension DMService {
    // MARK: - After a try

    /// Opened, or never going to be: nothing more to do for it.
    func settled(_ event: NostrEvent) {
        dmsOpened([event.id])
        refusedWraps.answered(event.id)
        forgetRefused(event.id)
        // The signer answered: the next failure starts the backoff over.
        if !signerWaiting.values.contains(where: { $0.kind == event.kind }) {
            signerLines[event.kind]?.attempt = 0
        }
    }

    /// The DM did not open. `usedKey`: the key in the app that tried, nil for
    /// a remote signer. Anything that may still work out stays waiting.
    func notOpened(_ event: NostrEvent, _ error: Error, usedKey: String?) {
        // Not a chat message, or this account's own key can't open it: it
        // will not change, so never try it again. Nor will a kind 4 that
        // isn't NIP-04 at all, once the signer has said no.
        let refused = Self.signerRefused(error)
        if Self.openFailure(error, usedKey: usedKey).isUnreadable(account: loadedAccountPubkey)
            || (refused && event.kind == 4 && !event.content.contains("?iv=")) {
            rememberUnreadableGiftWrap(event.id)
            settled(event)
            signerAnswered(event)
            return
        }
        // No key, or the signer was offline, timed out or refused: keep it.
        let mayAnswerLater = Self.signerMayAnswerLater(error)
        if mayAnswerLater {
            // No answer about a large one may only mean its request never got
            // through (`DMSignerLine.isLarge`). It is asked about again behind
            // the others, and kept on disk like a refused one, so its relay
            // counts as read.
            let large = Self.timedOut(error) && DMSignerLine.isLarge(event.content)
            signerLines[event.kind, default: .init()].noAnswer(event.id, large: large)
            if large {
                keepRefused(event)
                dmRefused(event.id)
            }
        } else {
            // Refused or an error that asking again won't change.
            refusedWraps.refused(event.id)
            if refused {
                keepRefused(event)
                dmRefused(event.id)
            }
            signerAnswered(event)
        }
        waitForSigner(event, autoRetry: mayAnswerLater)
    }

    /// The probe got an answer, so the signer is back: send every waiting
    /// message of its kind to it again.
    func signerAnswered(_ event: NostrEvent) {
        guard signerLines[event.kind, default: .init()].answered(event.id) else { return }
        signerLines[event.kind]?.attempt = 0
        releaseWaitingForSigner(kind: event.kind)
    }

    /// No answer (offline, not connected, timed out) is worth asking again on
    /// a timer. A refusal or a signer error is not: asking again unasked
    /// would put the same request in front of the person every few minutes.
    /// Those wait for Retry.
    static func signerMayAnswerLater(_ error: Error) -> Bool {
        switch error as? NIP46Error {
        case .timeout?, .offline?, .notConnected?: return true
        default: return false
        }
    }

    private static func timedOut(_ error: Error) -> Bool {
        if case .timeout? = error as? NIP46Error { return true }
        return false
    }

    // MARK: - Messages waiting for the signer

    func waitForSigner(_ event: NostrEvent, autoRetry: Bool) {
        // Out of the dedup set, so the relay's copy (on a refresh) or a retry
        // can bring it back in.
        seenGiftWrapIds.remove(event.id)
        signerWaiting[event.id] = event
        waitingForSignerCount = signerWaiting.count
        if autoRetry { scheduleSignerRetry(kind: event.kind) }
    }

    /// It goes to be tried now, from a retry or because a relay sent it again.
    func leavesSignerWaiting(_ event: NostrEvent) {
        guard signerWaiting.removeValue(forKey: event.id) != nil else { return }
        waitingForSignerCount = signerWaiting.count
    }

    /// The next message of `queue` to open (`DMSignerLine.goesBefore`).
    func popNext(_ queue: inout [NostrEvent], kind: Int) -> NostrEvent? {
        let line = signerLines[kind, default: .init()]
        guard let index = queue.indices.min(by: {
            line.goesBefore(Self.lineItem(queue[$0]), Self.lineItem(queue[$1]))
        }) else { return nil }
        return queue.remove(at: index)
    }

    private static func lineItem(_ event: NostrEvent) -> DMSignerLine.Item {
        (event.id, event.created_at, DMSignerLine.isLarge(event.content))
    }

    /// 10 s, 30 s, 1.5 min, then every 3 min, at most `maxSignerRetries`
    /// rounds (about 20 minutes). After that, Retry, a refresh or the next
    /// foreground asks again.
    static func signerRetryDelay(attempt: Int) -> TimeInterval {
        [10, 30, 90, 180][min(attempt, 3)]
    }

    private func scheduleSignerRetry(kind: Int) {
        var line = signerLines[kind, default: .init()]
        guard line.retry == nil, line.attempt < Self.maxSignerRetries else { return }
        let delay = Self.signerRetryDelay(attempt: line.attempt)
        line.attempt += 1
        line.retry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.signerLines[kind]?.retry = nil
            self.retryWaitingForSigner(userAsked: false, kinds: [kind])
        }
        signerLines[kind] = line
    }

    /// Sends every waiting message back through the queue. A success clears
    /// it; a failure puts it back in `signerWaiting` and schedules the next try.
    /// `userAsked`: the inbox's Retry. Only then do refused messages go back to
    /// the signer; an automatic round (a refresh, the next foreground, the
    /// backoff timer) leaves them waiting, and with a bunker asks nothing at
    /// all while the app is not in front (signer audit item 5).
    func retryWaitingForSigner(userAsked: Bool = true, kinds: [Int] = [1059, 4]) {
        guard !signerWaiting.isEmpty else { return }
        if userAsked {
            refusedWraps.userAskedAgain()
        } else if !mayAskActiveSigner {
            // Not in front: the next didBecomeActive asks (resumeSignerWorkInFront).
            signerWorkHeld = true
            return
        }
        for kind in kinds { retryLine(kind, userAsked: userAsked) }
    }

    private func retryLine(_ kind: Int, userAsked: Bool) {
        let waiting = signerWaiting.values.filter { $0.kind == kind }
        guard !waiting.isEmpty else { return }
        var line = signerLines[kind, default: .init()]
        // Asked for (Retry, refresh): once the automatic rounds are used up,
        // this allows one more, so a signer that comes back still gets asked.
        if line.retry == nil { line.attempt = min(line.attempt, Self.maxSignerRetries - 1) }
        // Parked after a timeout: ask about one message only. Its answer
        // releases the rest; no answer parks them all for the next round.
        // The probe is one the signer may be asked about: a refused one
        // would wait unasked and hold the whole queue behind it.
        let probe = line.gate.parked
            ? waiting.filter { userAsked || !refusedWraps.isRefused($0.id) }
                .min { line.goesBefore(Self.lineItem($0), Self.lineItem($1)) }
            : nil
        line.startRound(userAsked: userAsked)
        if let probe { line.probe(probe.id) }
        signerLines[kind] = line
        if let probe { tryAgain(probe) } else { releaseWaitingForSigner(kind: kind) }
    }

    private func releaseWaitingForSigner(kind: Int) {
        for event in signerWaiting.values.filter({ $0.kind == kind }) { tryAgain(event) }
    }

    private func tryAgain(_ event: NostrEvent) {
        if event.kind == 4 { handleIncomingNIP04(event) } else { handleIncomingGiftWrap(event) }
    }

    func clearSignerWaiting() {
        signerLines.values.forEach { $0.retry?.cancel() }
        signerLines = [:]
        refusedWraps.reset()
        refusedEvents = [:]
        signerWaiting.removeAll()
        waitingForSignerCount = 0
    }

    // MARK: - Refused messages on disk

    private func keepRefused(_ event: NostrEvent) {
        guard refusedEvents.updateValue(event, forKey: event.id) == nil else { return }
        saveRefusedEvents()
    }

    private func forgetRefused(_ id: String) {
        guard refusedEvents.removeValue(forKey: id) != nil else { return }
        saveRefusedEvents()
    }

    /// The cache has loaded: what the signer refused (or, too large, never
    /// answered about) in an earlier run waits again, and is asked about once.
    func resumeRefused(_ saved: [NostrEvent], known: Set<String>) {
        for event in saved where !known.contains(event.id) {
            refusedEvents[event.id] = event
            tryAgain(event)
        }
        if saved.contains(where: { known.contains($0.id) }) { saveRefusedEvents() }
    }
}
