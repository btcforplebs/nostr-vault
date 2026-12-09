package com.nostrvault.data.model

import java.time.Instant
import java.time.ZoneOffset

/**
 * An original 2013-17 Vine that diVine re-published on its own relay
 * (kind 34236 from `vine-archive-importer`). Twins: Apple `ClassicVine`,
 * web `classic-vines.js`, same rules.
 *
 * The event's `created_at` is the original Vine date and its pubkey is an
 * archive key, not the person, so the page shows the Vine name from the
 * `author` tag, the loop count and the year instead.
 */
data class ClassicVine(
    /** The Vine user name from the `author` tag; null when the tag is missing. */
    val author: String?,
    /** Original loop count; null when the tag is missing or not a number. */
    val loops: Long?,
    /** Year the Vine was posted (UTC). */
    val year: Int,
    /** The old `https://vine.co/v/...` link from the `r` tag. */
    val vineUrl: String?,
) {
    companion object {
        /**
         * The one relay with the archive. Its `#l` filter returns nothing and
         * `#platform` is ignored (checked 2026-12-09), so the archive is asked
         * for by date and every event is checked here.
         */
        const val RELAY = Reel.DIVINE_RELAY

        /** 2018-01-01 UTC: the archive runs to October 2017, diVine's own videos start in 2025. Search uses this. */
        const val BEFORE = 1_514_764_800L

        /**
         * 2017-01-18 UTC: where browsing starts. Archive entries after this are
         * user-submitted 3GPP phone clips that often won't play; web and Apple
         * start here too, so all three open on the same vine.
         */
        const val BROWSE_BEFORE = 1_484_697_600L

        const val LABEL = "vine-archive"

        /** Whether this event is one of the archived Vines. */
        fun isClassic(tags: List<List<String>>): Boolean = tags.any { tag ->
            tag.size >= 2 && (
                (tag[0] == "platform" && tag[1] == "vine") ||
                    (tag[0] == "l" && tag[1] == LABEL)
                )
        }

        /** The Vine details of an archived event, or null when it is not one. */
        fun from(tags: List<List<String>>, createdAt: Long): ClassicVine? {
            if (!isClassic(tags)) return null
            fun value(name: String) = tags.firstOrNull { it.size >= 2 && it[0] == name }?.get(1)?.trim()?.takeIf { it.isNotEmpty() }
            return ClassicVine(
                author = value("author"),
                loops = value("loops")?.toLongOrNull()?.takeIf { it >= 0 },
                year = Instant.ofEpochSecond(createdAt).atZone(ZoneOffset.UTC).year,
                vineUrl = value("r")?.takeIf { it.startsWith("https://vine.co/") },
            )
        }

        /** `1234567` → `1.2M loops`; `1` → `1 loop`. */
        fun loopsLabel(loops: Long): String {
            val count = when {
                loops >= 1_000_000_000 -> trim(loops / 1_000_000_000.0) + "B"
                loops >= 1_000_000 -> trim(loops / 1_000_000.0) + "M"
                loops >= 10_000 -> trim(loops / 1_000.0) + "K"
                else -> String.format(java.util.Locale.US, "%,d", loops)
            }
            return if (loops == 1L) "1 loop" else "$count loops"
        }

        private fun trim(value: Double): String {
            val oneDecimal = Math.floor(value * 10) / 10
            return if (oneDecimal >= 100 || oneDecimal == Math.floor(oneDecimal)) {
                oneDecimal.toLong().toString()
            } else {
                String.format(java.util.Locale.US, "%.1f", oneDecimal)
            }
        }
    }
}
