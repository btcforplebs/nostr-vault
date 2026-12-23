import Foundation

/// Moves each relay's DM marks as its reads finish and their messages open
/// (`DMReadProgress`, `DMRelayMark`).
extension DMService {
    /// These messages need nothing more: open, or never going to be.
    func dmsOpened(_ ids: Set<String>) {
        saveMarks(readProgress.opened(ids))
    }

    /// The DM did not open. `usedKey`: the key in the app that tried, nil for
    /// a remote signer. Anything that may still work out keeps the read open.
    func dmNotOpened(_ id: String, _ error: Error, usedKey: String?) {
        if Self.openFailure(error, usedKey: usedKey).isUnreadable(account: loadedAccountPubkey) {
            dmsOpened([id])
        } else if Self.signerRefused(error) {
            saveMarks(readProgress.signerRefused(id))
        }
    }

    /// EOSE and CLOSED for a DM read's REQ.
    func externalReadFrame(_ type: String, _ json: [Any]) {
        guard let subId = json[safe: 1] as? String else { return }
        if type == "EOSE" {
            saveMarks(readProgress.answered(subId: subId))
        } else if type == "CLOSED", (json[safe: 2] as? String)?.hasPrefix("auth-required") == true,
                  let read = readProgress.closedForAuth(subId: subId) {
            DMRelayMark.undo(read.startedAt, to: read.previous, read.kind, account: read.account, relay: read.relay)
        }
    }

    /// Once the messages are on disk: a mark saved before them would lose
    /// them if the app were killed in between.
    private func saveMarks(_ reads: [DMReadProgress.Read]) {
        guard !reads.isEmpty else { return }
        cacheWriter.flushThen { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for read in reads where self.readProgress.isStillDone(read) {
                    DMRelayMark.save(read.startedAt, read.kind, account: read.account, relay: read.relay)
                }
            }
        }
    }

    /// The signer answered, and not with the message. No answer, no session
    /// or a pending approval is not a refusal.
    static func signerRefused(_ error: Error) -> Bool {
        guard let error = error as? NIP46Error, !signerMayAnswerLater(error) else { return false }
        switch error {
        case .noAnswer, .cancelled, .authChallenge, .wrongAccount: return false
        default: return true
        }
    }
}
