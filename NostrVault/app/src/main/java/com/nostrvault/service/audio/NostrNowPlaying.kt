package com.nostrvault.service.audio

/**
 * What a follow is listening to now: their NIP-38 music status (kind 30315, `d` "music"), as gruuv, Amethyst and our
 * own Share Portal publish it (gruuv fit item 5, RESEARCH NV_GRUUV_FIT_2026_12_05). We published it but read it
 * nowhere. Web: nostr-now-playing.js. iOS: NostrNowPlaying.swift.
 */
data class NostrNowPlaying(
    val eventId: String,
    val pubkey: String,
    val createdAt: Long,
    /** "Song - Artist", as the client wrote it. */
    val text: String,
    /** Its `r` link, if any. */
    val link: String?,
    val expiresAt: Long?,
) {
    companion object {
        const val KIND = 30315
        /** How far back to ask. */
        const val SINCE_SECONDS = 6 * 60 * 60L
        /** A status with no `expiration` counts as now for this long. */
        const val STALE_SECONDS = 2 * 60 * 60L

        fun filter(authors: List<String>, now: Long): String =
            """{"kinds":[$KIND],"authors":[${authors.joinToString(",") { "\"$it\"" }}],"#d":["music"],"since":${now - SINCE_SECONDS}}"""

        /** Null unless it is a music status with text. */
        fun parse(kind: Int, eventId: String, pubkey: String, createdAt: Long, tags: List<List<String>>, content: String): NostrNowPlaying? {
            if (kind != KIND) return null
            fun first(name: String): String? =
                tags.firstOrNull { it.size >= 2 && it[0] == name && it[1].isNotBlank() }?.get(1)?.trim()
            if (first("d") != "music") return null
            val text = content.trim().takeIf { it.isNotEmpty() } ?: return null
            return NostrNowPlaying(
                eventId = eventId, pubkey = pubkey.lowercase(), createdAt = createdAt, text = text,
                link = first("r")?.takeIf { it.startsWith("https://") || it.startsWith("http://") },
                expiresAt = first("expiration")?.toLongOrNull(),
            )
        }

        /**
         * The newest status per person that still holds at [now]: not past its `expiration`, or, without one, no older
         * than [STALE_SECONDS]. An expired newest status means they stopped: an older one does not come back.
         * Newest first.
         */
        fun current(statuses: List<NostrNowPlaying>, now: Long): List<NostrNowPlaying> =
            statuses.groupBy { it.pubkey }
                .map { (_, v) -> v.maxWith(compareBy<NostrNowPlaying> { it.createdAt }.thenByDescending { it.eventId }) }
                .filter { s -> s.expiresAt?.let { it > now } ?: (now - s.createdAt <= STALE_SECONDS) }
                .sortedWith(compareByDescending<NostrNowPlaying> { it.createdAt }.thenBy { it.eventId })
    }
}
