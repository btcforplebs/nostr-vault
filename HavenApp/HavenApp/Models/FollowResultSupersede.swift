import Foundation

/// A follow shows "Followed" at once, and its new list is published after.
/// When that publish fails and the follow is put back, the red reason must
/// replace the green "Followed", not sit beside it (meshign#33: following
/// with no relay list showed both).
enum FollowResultSupersede {
    /// Whether a pill confirming `pillSubjects` comes down when the change
    /// for `failedSubjects` fails. Errors stay; a pill about someone else stays.
    static func dropsPill(isFailure: Bool, pillSubjects: Set<String>, failedSubjects: Set<String>) -> Bool {
        !isFailure && !pillSubjects.isDisjoint(with: failedSubjects)
    }
}
