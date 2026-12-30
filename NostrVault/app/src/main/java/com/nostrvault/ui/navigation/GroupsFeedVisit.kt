package com.nostrvault.ui.navigation

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.groups.RelayFeed
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * Opens the Feed tab on the Groups feed at one relay: the Feed button in a
 * relay's chats, and "Open" on its page. The twin of [RelayChatsVisit].
 */
object GroupsFeedVisit {
    /** The Groups feed is there to open. */
    val ready: Boolean get() = true

    data class Ask(val relay: String, val feed: RelayFeed?)

    /** The relay asked for, until the Groups feed takes it: it may not be built yet. */
    val asked = MutableStateFlow<Ask?>(null)
    /** A visit waiting for the Feed tab to come up. */
    internal val waiting = MutableStateFlow(false)

    /**
     * On the feed last used there, or on one of its special feeds. [relay] is
     * the relay's address, as [com.nostrvault.data.model.groups.GroupRef.relayUrl] writes it.
     */
    fun open(relay: String, feed: RelayFeed? = null) {
        asked.value = Ask(relay, feed)
        FeedTabPicker.request.value = FeedMode.GROUPS
        waiting.value = true
    }
}

/** Shows the Feed tab for a [GroupsFeedVisit]; the feed takes the relay itself. */
@Composable
internal fun GroupsFeedVisitEffect(showTab: (Screen) -> Unit) {
    val show by rememberUpdatedState(showTab)
    LaunchedEffect(Unit) {
        GroupsFeedVisit.waiting.collect { if (it) { GroupsFeedVisit.waiting.value = false; show(Screen.Feed) } }
    }
}
