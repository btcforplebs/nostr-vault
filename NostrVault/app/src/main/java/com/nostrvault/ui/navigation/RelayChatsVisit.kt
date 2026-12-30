package com.nostrvault.ui.navigation

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * Opens a group relay's chats in Messages: the Groups feed's Chats button. The
 * twin of [GroupsFeedVisit]. A stand-in until Messages has a relay's chats
 * (#4477): it opens the Groups list.
 */
object RelayChatsVisit {
    /** A visit waiting for the Messages tab to come up. */
    internal val waiting = MutableStateFlow(false)

    @Suppress("UNUSED_PARAMETER")
    fun open(relay: String) {
        MessagesDockPicker.request.value = MessagesDockMenu.Pick.AllGroups
        waiting.value = true
    }
}

/** Shows the Messages tab for a [RelayChatsVisit]; Messages takes the pick itself. */
@Composable
internal fun RelayChatsVisitEffect(showTab: (Screen) -> Unit) {
    val show by rememberUpdatedState(showTab)
    LaunchedEffect(Unit) {
        RelayChatsVisit.waiting.collect { if (it) { RelayChatsVisit.waiting.value = false; show(Screen.DMInbox) } }
    }
}
