package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote

/**
 * A repost opened in note detail shows the note it reposted (iOS #326). This
 * keeps who reposted it, so the hero can still say "X reposted" while the
 * original is the focused note.
 */
data class OpenedRepost(val originalId: String, val reposter: String) {
    /** The reposter to credit over [focused], or null once another note is focused. */
    fun reposterFor(focused: FeedNote?): String? = reposter.takeIf { focused?.id == originalId }

    companion object {
        /** Null when the repost itself is shown (its original was not found). */
        fun of(repost: FeedNote, shown: FeedNote): OpenedRepost? =
            if (shown.id == repost.id) null else OpenedRepost(shown.id, repost.publisher)
    }
}
