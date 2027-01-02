import Foundation

/// A signer account's Create tap on a relay that wants a sign-in first
/// (`GroupCreateSignIn`): ask the signer app once, for this relay alone, keep
/// the connection while it answers, and let the relay's answer to the create
/// sent once more decide. Everywhere else a signer account signs in only
/// through "Sign in now"; other admin actions are untouched.
extension GroupService {
    /// The relay answered create `id` on `socket`. True when this asked the
    /// signer (or failed the create because it couldn't): the caller stops there.
    func askSignerForCreate(_ id: String, answer: GroupFrames.Answer, willResend: Bool, on socket: GroupSocket) -> Bool {
        // A key in the app signs in by itself already: as today.
        guard !RelayAuthResponder.shared.currentPolicy.signsSilently,
              var p = pendingLeaves[id], var ask = p.signIn,
              ask.shouldAsk(answer, willResend: willResend) else { return false }
        p.signIn = ask
        pendingLeaves[id] = p
        // No challenge on this connection yet, or nothing to sign with.
        guard socket.signInForRefused(id) else {
            finishLeave(id) { $0.fail(GroupCreateSignIn.needed) }
            return true
        }
        p.onAskSigner?()
        waitForSignIn(id, on: socket)
        return true
    }

    /// Watches the sign-in for create `id` until the signer and the relay
    /// have answered: the resent create's OK ends it (`answered`); a declined,
    /// timed-out or refused sign-in ends it here. `createGroup` keeps the
    /// relay's socket open meanwhile (`joiningRelays`).
    private func waitForSignIn(_ id: String, on socket: GroupSocket) {
        let gen = generation
        Task { @MainActor [weak self] in
            let start = Date()
            var last: RelayAuthState.SignInProgress?
            var since = start
            while true {
                try? await Task.sleep(nanoseconds: UInt64(GroupCreateSignIn.step * 1_000_000_000))
                guard let self, gen == self.generation, self.pendingLeaves[id] != nil else { return }
                let progress = socket.signInProgress
                if progress != last { last = progress; since = Date() }
                if let why = GroupCreateSignIn.verdict(progress, elapsed: Date().timeIntervalSince(start),
                                                       settled: Date().timeIntervalSince(since)) {
                    self.finishLeave(id) { $0.fail(why) }
                    return
                }
            }
        }
    }
}
