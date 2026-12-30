package com.nostrvault.ui.navigation

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * Opens a group relay's chats in Messages, from anywhere: the Groups feed's
 * Chats button calls [open]. The twin of [GroupsFeedVisit].
 */
object RelayChatsVisit {
    /** A visit waiting for the Messages tab to come up. */
    internal val waiting = MutableStateFlow(false)

    /** [relay] is the relay's address, as [com.nostrvault.data.model.groups.GroupRef.relayUrl] writes it. */
    fun open(relay: String) {
        MessagesDockPicker.request.value = MessagesDockMenu.Pick.Relay(relay)
        waiting.value = true
    }
}

/** Shows the Messages tab for a [RelayChatsVisit]; Messages takes the relay itself. */
@Composable
internal fun RelayChatsVisitEffect(showTab: (Screen) -> Unit) {
    val show by rememberUpdatedState(showTab)
    LaunchedEffect(Unit) {
        RelayChatsVisit.waiting.collect { if (it) { RelayChatsVisit.waiting.value = false; show(Screen.DMInbox) } }
    }
}
