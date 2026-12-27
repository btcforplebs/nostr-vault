import Foundation

/// Whether a relay's reason (CLOSED, or OK false) asks for a sign-in. NIP-01
/// puts `auth-required:` first, but relay.nostr.net writes
/// `ERROR: auth-required: ...`. This only reads the words: whether to sign in
/// there is the caller's decision, as before. Android twin: `AuthRequired.kt`.
enum AuthRequired {
    /// The standard words. All a relay that isn't your own is read for.
    static func first(_ reason: String?) -> Bool { reason?.hasPrefix("auth-required") ?? false }

    /// Also with one word and a colon in front. Not when a sentence only mentions it.
    static func asks(_ reason: String?) -> Bool {
        guard let reason else { return false }
        return first(reason) || reason.range(of: #"^\s*([A-Za-z_-]+:\s*)?auth-required:"#,
                                             options: [.regularExpression, .caseInsensitive]) != nil
    }
}
