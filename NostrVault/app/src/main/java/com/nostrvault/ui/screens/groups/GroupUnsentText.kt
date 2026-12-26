package com.nostrvault.ui.screens.groups

import androidx.compose.runtime.mutableStateMapOf
import com.nostrvault.data.model.groups.GroupRef

/**
 * Group messages that didn't go out after their chat was left (GroupChatScreen's send outlives the
 * screen): the words wait here, for the account that wrote them, until that account opens the chat.
 * In memory only. Main thread.
 */
internal object GroupUnsentText {
    data class Unsent(val text: String, val mentions: Map<String, String>)

    private val held = mutableStateMapOf<Pair<String, GroupRef>, Unsent>()

    fun keep(account: String, ref: GroupRef, text: String, mentions: Map<String, String>) {
        if (account.isNotEmpty() && text.isNotBlank()) held[account to ref] = Unsent(text, mentions)
    }

    fun peek(account: String, ref: GroupRef): Unsent? = held[account to ref]

    fun take(account: String, ref: GroupRef): Unsent? = held.remove(account to ref)
}
