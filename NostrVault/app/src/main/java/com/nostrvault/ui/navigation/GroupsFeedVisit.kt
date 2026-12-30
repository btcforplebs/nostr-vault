package com.nostrvault.ui.navigation

/**
 * Opens a group relay in Feed's Groups feed, from its chats in Messages.
 * A stand-in until that feed is built (Tao): [ready] is false, so no Feed
 * button shows. The twin of [RelayChatsVisit].
 */
object GroupsFeedVisit {
    /** The Groups feed is there to open. */
    val ready: Boolean get() = false

    @Suppress("UNUSED_PARAMETER")
    fun open(relay: String) = Unit
}
