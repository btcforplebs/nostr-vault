package com.nostrvault.data.podcast

import java.security.MessageDigest
import java.util.UUID

/**
 * A podcast show, episode or publisher as NIP-73 names it, so a note, a
 * like, a zap or a NIP-22 comment can point at it with `i`/`k` tags.
 *
 * - Show: `["i","podcast:guid:<feed guid>",hint]` + `["k","podcast:guid"]`
 * - Episode: `["i","podcast:item:guid:<item guid>",hint]` + `["k","podcast:item:guid"]`
 * - Publisher: `["i","podcast:publisher:guid:<guid>",hint]` + `["k","podcast:publisher:guid"]`
 *
 * GUIDs are opaque strings compared exactly: item GUIDs are often URLs, not
 * UUIDs. Spec: https://github.com/nostr-protocol/nips/blob/master/73.md
 * Apple twin: Models/Podcast/PodcastID.swift.
 */
sealed class PodcastId {
    /** The GUID itself, without the NIP-73 prefix. */
    abstract val guid: String

    data class Show(override val guid: String) : PodcastId()
    data class Episode(override val guid: String) : PodcastId()
    data class Publisher(override val guid: String) : PodcastId()

    /** The `k` tag value for this kind of ID. */
    val kind: String
        get() = when (this) {
            is Show -> "podcast:guid"
            is Episode -> "podcast:item:guid"
            is Publisher -> "podcast:publisher:guid"
        }

    /** The `i` tag value: the prefix and the GUID. */
    val value: String
        get() = when (this) {
            is Show -> SHOW_PREFIX + guid
            is Episode -> EPISODE_PREFIX + guid
            is Publisher -> PUBLISHER_PREFIX + guid
        }

    /** The `i` and `k` tags for an event about this item. `hint` is a URL a client may open. */
    fun tags(hint: String? = null): List<List<String>> {
        val i = mutableListOf("i", value)
        if (!hint.isNullOrEmpty()) i.add(hint)
        return listOf(i, listOf("k", kind))
    }

    /** The NIP-22 root tags (`I`/`K`) for a top-level comment on this item. */
    fun rootTags(hint: String? = null): List<List<String>> =
        tags(hint).map { t -> listOf(t[0].uppercase()) + t.drop(1) }

    companion object {
        const val SHOW_PREFIX = "podcast:guid:"
        const val EPISODE_PREFIX = "podcast:item:guid:"
        const val PUBLISHER_PREFIX = "podcast:publisher:guid:"

        /** The podcast namespace's UUIDv5 namespace for feed GUIDs (guid.md). */
        val FEED_GUID_NAMESPACE: UUID = UUID.fromString("ead4c236-bf58-58c6-a2c6-a6b28d128cb6")

        /**
         * Reads an `i` tag value. Longest prefix first, so the order never
         * matters by accident. An empty GUID is not an ID.
         */
        fun fromValue(value: String): PodcastId? {
            val pairs: List<Pair<String, (String) -> PodcastId>> = listOf(
                EPISODE_PREFIX to ::Episode,
                PUBLISHER_PREFIX to ::Publisher,
                SHOW_PREFIX to ::Show,
            )
            for ((prefix, make) in pairs) {
                if (!value.startsWith(prefix)) continue
                val guid = value.substring(prefix.length)
                return if (guid.isEmpty()) null else make(guid)
            }
            return null
        }

        /** Every podcast ID in an event's lowercase `i` tags, with each tag's URL hint, in order, no repeats. */
        fun allInTags(tags: List<List<String>>): List<Pair<PodcastId, String?>> {
            val seen = HashSet<PodcastId>()
            val out = mutableListOf<Pair<PodcastId, String?>>()
            for (tag in tags) {
                if (tag.size < 2 || tag[0] != "i") continue
                val id = fromValue(tag[1]) ?: continue
                if (!seen.add(id)) continue
                out.add(id to tag.getOrNull(2)?.takeIf { it.isNotEmpty() })
            }
            return out
        }

        /**
         * The GUID a feed has when it carries no `<podcast:guid>`: a UUIDv5
         * of the feed URL with its scheme and trailing slashes taken off, as
         * the namespace defines. Lowercase, as the spec's examples are.
         */
        fun feedGuid(feedUrl: String): String {
            var s = feedUrl.trim()
            val at = s.indexOf("://")
            if (at >= 0) s = s.substring(at + 3)
            s = s.trimEnd('/')
            return uuidV5(FEED_GUID_NAMESPACE, s).toString().lowercase()
        }

        /** RFC 4122 §4.3 name-based UUID, SHA-1 flavour. */
        fun uuidV5(namespace: UUID, name: String): UUID {
            val ns = ByteArray(16)
            for (i in 0 until 8) ns[i] = (namespace.mostSignificantBits ushr (56 - 8 * i)).toByte()
            for (i in 0 until 8) ns[8 + i] = (namespace.leastSignificantBits ushr (56 - 8 * i)).toByte()
            val sha = MessageDigest.getInstance("SHA-1").digest(ns + name.toByteArray(Charsets.UTF_8))
            val h = sha.copyOf(16)
            h[6] = ((h[6].toInt() and 0x0F) or 0x50).toByte()
            h[8] = ((h[8].toInt() and 0x3F) or 0x80).toByte()
            var msb = 0L
            var lsb = 0L
            for (i in 0 until 8) msb = (msb shl 8) or (h[i].toLong() and 0xFF)
            for (i in 8 until 16) lsb = (lsb shl 8) or (h[i].toLong() and 0xFF)
            return UUID(msb, lsb)
        }
    }
}
