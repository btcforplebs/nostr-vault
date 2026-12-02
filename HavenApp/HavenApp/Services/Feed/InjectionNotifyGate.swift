import Foundation

/// When the feed's injection tells the Vault to refresh
/// (`.feedInjectionComplete`). It used to post at send time, before the
/// relay had stored the note, and at most once per 30 s with no trailing
/// post: the refresh could read the store too early, and a second note
/// inside the 30 s got no refresh at all. Now the post waits for the relay's
/// OK, and an OK inside the gap is answered by one post at the gap's end.
enum InjectionNotifyGate {
    /// Fewest seconds between two posts (each one refreshes the Vault).
    static let minGap: TimeInterval = 30
    /// Quiet time after an OK, so a burst of OKs makes one post.
    static let settle: TimeInterval = 1

    /// When to post for a relay OK that arrived at `now`, or nil when a
    /// post is already scheduled (it comes later than this OK, so it
    /// covers it).
    static func fireDate(now: Date, lastPost: Date, pending: Date?) -> Date? {
        guard pending == nil else { return nil }
        return max(now.addingTimeInterval(settle), lastPost.addingTimeInterval(minGap))
    }

    /// Whether a relay message is an accepted `["OK", id, true, …]`. A
    /// refusal stored nothing, so it moves no refresh.
    static func isAcceptedOK(_ text: String) -> Bool {
        guard text.hasPrefix("[\"OK\""),
              let data = text.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any],
              arr.count >= 3 else { return false }
        return arr[2] as? Bool == true
    }
}
