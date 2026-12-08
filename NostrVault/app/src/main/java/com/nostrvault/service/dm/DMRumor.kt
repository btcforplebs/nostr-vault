package com.nostrvault.service

/**
 * What a NIP-17 rumor is besides its content: a kind 14 message, or a kind 15 file message
 * ([DMFile]) whose file tags follow the p tag, as the web's rumorFor (dms.js). [notBefore] dates it
 * no earlier than that second, so a photo sent after its words sorts below them.
 */
data class DMRumor(
    val kind: Int = 14,
    val fileTags: List<List<String>> = emptyList(),
    val notBefore: Long = 0,
    /**
     * A room's members (DMRoom): every one is named in a `p`, whoever the copy is sealed to, so all
     * of them file it under the same room. Empty for a one-to-one message.
     */
    val to: List<String> = emptyList(),
    /** The rumor's exact time when set: each member's copy of a room message is the same rumor. */
    val at: Long = 0,
    /** The rumor id of the message this one replies to (DMReply); null for none. */
    val replyTo: String? = null,
) {
    fun build(senderPubkey: String, recipientPubkey: String, content: String): String =
        EventPublisher.buildUnsignedEvent(
            pubkey = senderPubkey,
            kind = kind,
            content = content,
            tags = to.ifEmpty { listOf(recipientPubkey) }.map { listOf("p", it) } + fileTags +
                listOfNotNull(replyTo?.let { DMReply.tag(it) }),
            notBefore = notBefore,
            at = at,
        )

    /**
     * The NIP-01 id of the rumor [build] makes, which a reaction names. Only stable with [at] set:
     * otherwise each build takes the clock again.
     */
    fun id(senderPubkey: String, recipientPubkey: String, content: String): String? =
        com.nostrvault.util.NostrEventId.of(
            kotlinx.serialization.json.Json.parseToJsonElement(build(senderPubkey, recipientPubkey, content))
                as kotlinx.serialization.json.JsonObject,
        )

    companion object {
        fun file(message: DMFile.Message, notBefore: Long = 0) = DMRumor(15, message.tags, notBefore)
    }
}

/** A locked photo to send ([DMFile.fileMessage]), dated no earlier than [notBefore]. */
data class DMFileSend(val message: DMFile.Message, val notBefore: Long = 0)
