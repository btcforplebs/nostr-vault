package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch

/**
 * A note you just posted joins your open profile at once, the way it joins a
 * thread, instead of after a refresh; one taken back (Cancel or Edit on the
 * countdown, an account switch) leaves it again (meshign#33). iOS
 * `OwnPostedNote` + ProfileFeedLoader's `havenOwnNotePosted`.
 */
internal object ProfileOwnPosts {
    /** Whether a note by [author] goes on the profile of [profilePubkey]: only that person's own. */
    fun belongs(author: String, profilePubkey: String): Boolean =
        profilePubkey.isNotEmpty() && author.equals(profilePubkey, ignoreCase = true)

    fun follow(
        scope: CoroutineScope,
        posted: Flow<FeedNote>,
        withdrawn: Flow<String>,
        profilePubkey: () -> String,
        add: (FeedNote) -> Unit,
        drop: (String) -> Unit,
    ) {
        scope.launch { posted.collect { if (belongs(it.pubkey, profilePubkey())) add(it) } }
        scope.launch { withdrawn.collect(drop) }
    }
}
