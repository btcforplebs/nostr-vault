package com.nostrvault.service

import kotlinx.serialization.Serializable

@Serializable
data class DMMessage(
    val id: String,
    val content: String,
    val timestamp: Long,
    val senderPubkey: String,
    val isFromMe: Boolean,
    val isNIP04: Boolean = false,
    /** Your own message still on its way, or refused everywhere; null once a relay took it (DMDelivery). */
    val sendState: DMSendState? = null,
    /** Why a [DMSendState.FAILED] message didn't go out, in words for the bubble. */
    val failure: String? = null,
    /**
     * The words to send again on Try again after a restart, when the signed copy is gone. Only for a plain
     * text message: a locked photo's link carries its key and is never resent as text.
     */
    val resendText: String? = null,
    /**
     * Your own copy's gift wrap id, recorded when this device sealed it. Its echo from a relay is this
     * bubble only by that id, never by its words: two sends of "ok" are two messages (Tron, #2948 MUST 1).
     */
    val selfWrapId: String? = null,
    /**
     * The NIP-01 id of its kind 14/15 rumor (NostrEventId), which a reaction names in its `e` tag.
     * Null for NIP-04 and for messages saved before reactions.
     */
    val rumorId: String? = null,
    /** The other gift wraps this same message came in (DMRepeat); never opened again. */
    val otherWraps: List<String> = emptyList(),
    /** The rumor id of the message this one replies to (DMReply); null for none. */
    val replyTo: String? = null,
    /** Its custom emoji (MessageEmoji); none for messages saved before they were kept. */
    val emoji: List<CustomEmoji> = emptyList(),
)

/** Where your own message is (Messages check A2; web `net/dms.js` pending/failed). */
@Serializable
enum class DMSendState { SENDING, FAILED }
