package com.nostrvault.ui.screens.profile

/**
 * Where the follow list page puts each row, held while the page is open: a follow, unfollow or rollback changes
 * only the row's button, and the row moves to its new group the next time the page opens.
 *
 * Before, every tap re-grouped the rows at once (a new follow jumped up into "Follows", a failed one dropped back,
 * an unfollow on your own Following tab took the row away), so the rows under the thumb moved and the next tap hit
 * someone else's "Following" button, which unfollows in one tap (user report, 3.5.4 (185), 2027-01-02: 20 follows
 * gone while following people back).
 *
 * Until the account's follow list is known, rows follow it live: that is the list loading, not a tap. One instance
 * per page ([FollowListViewModel]).
 */
class FollowListPlacement {
    private var groups: Set<String>? = null
    private var rows: List<String>? = null

    /** The follows the rows are grouped by: [followed] as it was when the list became [known], kept from then on. */
    @Synchronized
    fun groups(followed: List<String>, known: Boolean): Set<String> {
        groups?.let { return it }
        val now = followed.toHashSet()
        if (known) groups = now
        return now
    }

    /**
     * Your own Following tab's rows: [following] as it was when the list became [known]. A row unfollowed since
     * stays (its button says Follow); someone followed since, in another app, goes at the end.
     */
    @Synchronized
    fun rows(following: List<String>, known: Boolean): List<String> {
        val held = rows ?: return following.also { if (known) rows = it }
        val have = held.toHashSet()
        val added = following.filter { it !in have }
        return if (added.isEmpty()) held else (held + added).also { rows = it }
    }
}
