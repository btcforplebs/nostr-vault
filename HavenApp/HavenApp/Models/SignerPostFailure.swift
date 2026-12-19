import Foundation

/// What the composer says when a remote signer didn't sign a post. The note
/// is never lost: the text stays in the composer, its draft is saved before
/// the signer is asked, and the alert offers Try Again (meshign#33).
enum SignerPostFailure {
    static let fallbackReason = "Your signer didn't sign it."

    static func message(_ reason: String?) -> String {
        let why = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (why.isEmpty ? fallbackReason : why) + " Your note is still here and saved as a draft."
    }
}
