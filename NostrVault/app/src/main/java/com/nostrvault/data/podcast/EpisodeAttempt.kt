package com.nostrvault.data.podcast

import com.nostrvault.service.NostrEvent

/**
 * An episode one New episode form signed and sent, with no relay known to have taken it. It may still be out there
 * (a relay's answer can get lost), and a second kind 54 doesn't replace the first, so the next tap goes by
 * [nextTry]. Apple twin: `EpisodeAttempt` and `ShowPublishFlow.nextTry`.
 */
class EpisodeAttempt {
    class Sent(val event: NostrEvent, val episode: PodcastEventBuilder.Episode, val show: String, val owner: String)

    var sent: Sent? = null

    enum class NextTry {
        /** Nothing is out there: sign and send. */
        SIGN,

        /** The same episode: send the very same signed event again. */
        RESEND,

        /** It was changed since: take the first one back, then sign the new one. */
        REPLACE,
    }

    fun nextTry(now: PodcastEventBuilder.Episode, show: String): NextTry {
        val s = sent ?: return NextTry.SIGN
        // The clock moved on, not the episode.
        val same = s.episode.copy(publishedAt = now.publishedAt) == now && s.show.equals(show, ignoreCase = true)
        return if (same) NextTry.RESEND else NextTry.REPLACE
    }

    companion object {
        /** The deletion request for an episode that was sent but isn't wanted. */
        fun takeBackTags(eventId: String): List<List<String>> =
            listOf(listOf("e", eventId), listOf("k", PodcastDiscoveryKind.NATIVE_EPISODE.toString()))
    }
}
