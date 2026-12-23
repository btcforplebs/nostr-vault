package com.nostrvault.service

import com.nostrvault.data.model.DMTrust
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged

/**
 * Whether the pictures and videos in [conversation] wait for a tap: until it
 * is out of Requests (someone in your web, or you wrote to them), opening it
 * must not reach the server a stranger's link names.
 */
fun DMService.holdsMedia(conversation: String): Flow<Boolean> =
    combine(_conversations, dmTrustedPubkeys) { all, trusted -> DMHeldMedia.holds(conversation, all, trusted, nostrService.activeHexPubkey) }
        .distinctUntilChanged()

/** [holdsMedia] now, for the first frame: a picture from someone you know never starts as a box. */
fun DMService.holdsMediaNow(conversation: String): Boolean =
    DMHeldMedia.holds(conversation, _conversations.value, dmTrustedPubkeys.value, nostrService.activeHexPubkey)

internal object DMHeldMedia {
    /** The inbox's own rule (DMTrust). Held while the trusted people aren't loaded yet. */
    fun holds(conversation: String, all: List<DMConversation>, trusted: Set<String>, me: String): Boolean {
        val youWrote = all.firstOrNull { it.id == conversation }?.messages?.any { it.isFromMe } == true
        return !DMTrust.isInbox(conversation, youWrote, trusted, setOf(me).filterTo(mutableSetOf()) { it.isNotEmpty() })
    }
}
