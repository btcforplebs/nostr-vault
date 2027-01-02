import Foundation

/// A signer account taps Create and the group's relay wants a sign-in first
/// (pyramid: "auth-required: must authenticate before creating a group").
/// Such an account never signs in by itself (only "Sign in now"), so this
/// one tap may ask the signer app once, for this relay alone, and the create
/// goes out once more after the relay accepts the sign-in. Never a loop: one
/// ask per tap. Logen 2027-01-02, RESEARCH/NV_GROUP_CREATE_SIGNIN_AND_PICTURE_2027_01_02.md.
/// Used by `GroupService.createGroup`; free of app types for MediaLogicTests.
struct GroupCreateSignIn: Equatable {
    static let asking = "Approve the sign-in in your signer app."
    static let needed = "This relay needs you to sign in first. Approve it in your signer app, then tap Create again."
    static let refused = "This relay didn't accept the sign-in."

    /// How long the signer and the resend may take: the NIP-46 sign call's
    /// own 90 s limit plus the resend (`WebSocketClient.PublishTimeout.holdCap`).
    static let cap: TimeInterval = 95
    /// A refusal of the sign-in waits this long for the relay's own words
    /// on the resent create, which may be on their way.
    static let refusedGrace: TimeInterval = 1
    /// How often the wait looks at the socket.
    static let step: TimeInterval = 0.25

    private(set) var asked = false

    /// The relay's answer to the create. True once: it refused with
    /// "auth-required" and nobody will sign in by themselves (`willResend`
    /// false), so now is the one time to ask the signer.
    mutating func shouldAsk(_ answer: GroupFrames.Answer, willResend: Bool) -> Bool {
        guard !asked, !willResend, case let .ok(_, false, message) = answer,
              GroupFrames.isAuthRequired(message) else { return false }
        asked = true
        return true
    }

    /// While the signer is asked: nil keeps waiting, otherwise the create's
    /// failure. `elapsed`: since the ask; `settled`: since `progress` last changed.
    static func verdict(_ progress: RelayAuthState.SignInProgress, elapsed: TimeInterval, settled: TimeInterval) -> String? {
        switch progress {
        case .signing: return elapsed >= cap ? needed : nil
        // Signed in: the resent create's OK is on its way.
        case .signedIn: return elapsed >= cap ? GroupSend.timedOut : nil
        case .none, .notSigned: return needed
        case .refused: return settled >= refusedGrace ? refused : nil
        }
    }
}
