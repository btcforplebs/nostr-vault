package com.nostrvault.ui.screens

import com.nostrvault.data.model.LongFormDraft
import com.nostrvault.data.model.PollDraft
import com.nostrvault.service.NostrEvent
import kotlinx.serialization.Serializable
import java.io.File
import java.security.MessageDigest

/**
 * An article, recipe or poll that was signed and handed to the relays, with no relay known to have taken it. Kept with
 * its draft ([ComposerDraft.attempt]) so trying again, now or after a restart, can't post it twice: a relay may have
 * taken it and its answer been lost.
 */
@Serializable
data class SendAttempt(
    /** What was sent, as [of] sums it up. */
    val fingerprint: String,
    /** Unix seconds of the tap; a poll's closing time counts from it. */
    val tappedAt: Long,
    val event: NostrEvent,
) {
    private val endsAt: Long? get() = event.tags.firstOrNull { it.size >= 2 && it[0] == "endsAt" }?.get(1)?.toLongOrNull()

    /** The article's address, which a new version keeps so it replaces this one. */
    val identifier: String? get() = event.tags.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1)

    /** Whether to send this very event again for the same article. Later it is signed anew, so it isn't dated in the past. */
    fun repeatsArticle(fingerprint: String, now: Long): Boolean =
        this.fingerprint == fingerprint && now - event.createdAt < RESEND_FOR_SECS

    /** Voting on it hasn't ended. */
    fun isOpen(now: Long): Boolean = endsAt?.let { it > now } ?: true

    /** Whether to send this very event again for the same poll: same question and options, closing at the same time or as long after the tap. */
    fun repeatsPoll(draft: PollDraft, now: Long): Boolean {
        if (fingerprint != of(draft) || !isOpen(now)) return false
        val ends = endsAt
        val wanted = draft.endsAt
        if (ends == null || wanted == null) return ends == wanted
        return ends == wanted || kotlin.math.abs((ends - tappedAt) - (wanted - now)) <= 1
    }

    companion object {
        const val RESEND_FOR_SECS = 15 * 60L

        fun of(draft: LongFormDraft, cover: File?): String =
            hash(listOf(draft.title, draft.summary, draft.body, draft.recipe.toString()).map { it.toByteArray() } +
                listOf(cover?.takeIf { it.exists() }?.readBytes() ?: ByteArray(0)))

        /** The question and options; the closing time is compared on its own. */
        fun of(draft: PollDraft): String =
            hash((listOf(draft.trimmedQuestion, draft.type.name) + draft.filledOptions).map { it.toByteArray() })

        private fun hash(parts: List<ByteArray>): String {
            val md = MessageDigest.getInstance("SHA-256")
            for (p in parts) { md.update("${p.size}:".toByteArray()); md.update(p) }
            return md.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
