package com.nostrvault.ui.screens.feed.relays

import com.nostrvault.data.model.FeedNote
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow

/**
 * A post from the Relays feed's composer, sent once at least one picked
 * relay said OK, with the relays that took it. The feed shows it only then
 * (plan §2e): never from the note list, the vault or an optimistic insert.
 */
object RelaysFeedPosted {
    private val _posts = MutableSharedFlow<Pair<FeedNote, List<String>>>(extraBufferCapacity = 8)
    val posts: SharedFlow<Pair<FeedNote, List<String>>> = _posts.asSharedFlow()

    fun accepted(note: FeedNote, relays: List<String>) {
        _posts.tryEmit(note to relays)
    }
}
