package com.nostrvault.ui.notification

/**
 * A follow shows "Followed" at once and its new list is published after. When
 * that publish fails and the follow is put back, the red reason replaces the
 * green "Followed" (or "Unfollowed") for the same person, instead of sitting
 * beside it (meshign#33: following with no relay list showed both). iOS
 * `FollowResultSupersede`.
 */
internal object FollowResultSupersede {
    /** Whether a pill confirming [pillSubjects] comes down when the change for [failedSubjects] fails. */
    fun dropsPill(isFailure: Boolean, pillSubjects: Set<String>, failedSubjects: Set<String>): Boolean =
        !isFailure && pillSubjects.any { it in failedSubjects }

    /** The success pills to take down when the change for [failed] fails. */
    fun pillsToDrop(notifications: List<AppNotification>, failed: Collection<String>): List<String> {
        val subjects = failed.toSet()
        return notifications.filterIsInstance<FollowNotification>().filter { pill ->
            val done = pill.kind == FollowKind.FOLLOWED || pill.kind == FollowKind.UNFOLLOWED
            done && dropsPill(isFailure = false, pillSubjects = setOfNotNull(pill.pubkey), failedSubjects = subjects)
        }.map { it.id }
    }
}
