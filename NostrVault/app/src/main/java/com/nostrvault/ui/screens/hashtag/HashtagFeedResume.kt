package com.nostrvault.ui.screens

/**
 * Whether the topic feed keeps the posts on hand when it restarts
 * ([HashtagNotesViewModel.start]) or clears them and loads again. Clearing
 * empties the list, so the reader lands back at the top.
 *
 * A follow only adds people: every post on hand is still allowed, and the
 * new subscription just brings more. Wiping on it threw the reader to the
 * top on every follow from the topic feed (NU2, bug + perf day 2026-12-05).
 * An unfollow, a shield change, other tags or a screening switch still
 * reload, because posts on hand may no longer belong.
 */
object HashtagFeedResume {
    fun resumes(
        switchingScreen: Boolean,
        sameTags: Boolean,
        hasPosts: Boolean,
        screenedOpen: Boolean,
        oldFollows: Set<String>,
        newFollows: Set<String>,
        oldTrust: Set<String>?,
        newTrust: Set<String>?,
    ): Boolean {
        if (switchingScreen || !sameTags || !hasPosts) return false
        // Screened and open to everyone: follows don't change what's shown.
        if (screenedOpen) return true
        if (!newFollows.containsAll(oldFollows)) return false
        return when {
            oldTrust == null && newTrust == null -> true
            oldTrust == null || newTrust == null -> false
            else -> newTrust.containsAll(oldTrust)
        }
    }
}
