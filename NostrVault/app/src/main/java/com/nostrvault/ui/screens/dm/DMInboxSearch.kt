package com.nostrvault.ui.screens.dm

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.DMConversation

/**
 * Messages search (Logen 2026-11-03, c2bba1de): names and message text, on the device only. It reads the
 * conversations already in memory (messages already decrypted) and never sends the query anywhere.
 */
internal object DMInboxSearch {
    /** The conversations matching [query]: by the person's name, display name or NIP-05, or any message's text. */
    fun filter(
        conversations: List<DMConversation>,
        query: String,
        profileFor: (String) -> FeedProfile?,
    ): List<DMConversation> {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return conversations
        return conversations.filter { c -> matches(c, com.nostrvault.data.model.DMRoom.members(c.id).map(profileFor), q) }
    }

    /** The newest message with the words of [query], for its chat to open at; null when only the name matched. */
    fun messageFound(conversation: DMConversation, query: String): String? {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return null
        return conversation.messages.lastOrNull { it.content.lowercase().contains(q) }?.id
    }

    /** By any member's names in a room (DMRoom), the one person's in a one-to-one thread. */
    private fun matches(conversation: DMConversation, profiles: List<FeedProfile?>, q: String): Boolean {
        val names = profiles.flatMap { listOfNotNull(it?.displayName, it?.name, it?.nip05) }
        if (names.any { it.lowercase().contains(q) }) return true
        return conversation.messages.any { it.content.lowercase().contains(q) }
    }
}
