package com.nostrvault.ui.screens.dm

import com.nostrvault.service.DMMessage
import com.nostrvault.ui.screens.groups.GroupMediaSender

/**
 * What was typed or picked in a conversation whose page went away with it still in the box: the right-hand pane
 * closes for another chat, a profile or a turn of the phone, and a send can fail after its page was left. It waits
 * here, for the account that wrote it, until that account opens the conversation. In memory only. Main thread.
 */
internal object DMHeldDrafts {
    data class Held(
        val text: String,
        val mentions: Map<String, String> = emptyMap(),
        val media: List<GroupMediaSender.Item> = emptyList(),
        val replyTo: DMMessage? = null,
    )

    private val held = HashMap<Pair<String, String>, Held>()

    /** Added to what already waits there, if anything does. */
    fun keep(account: String, conversation: String, draft: Held) {
        if (account.isEmpty() || (draft.text.isBlank() && draft.media.isEmpty())) return
        val before = held[account to conversation]
        held[account to conversation] = if (before == null) draft else Held(
            text = listOf(before.text, draft.text).filter { it.isNotBlank() }.joinToString("\n"),
            mentions = before.mentions + draft.mentions,
            media = before.media + draft.media,
            replyTo = draft.replyTo ?: before.replyTo,
        )
    }

    fun take(account: String, conversation: String): Held? = held.remove(account to conversation)
}
