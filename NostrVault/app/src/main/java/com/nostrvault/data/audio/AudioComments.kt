package com.nostrvault.data.audio

import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.WebGate
import com.nostrvault.data.podcast.PodcastId

/**
 * The fields of a signature-checked Nostr event the Audio comments read, so the rules compile without relay code.
 * iOS: PodcastDiscoveryEvent.
 */
data class AudioEvent(
    val id: String,
    val pubkey: String,
    val createdAt: Long,
    val kind: Int,
    val tags: List<List<String>>,
    val content: String,
) {
    fun value(name: String): String? = tags.firstOrNull { it.size >= 2 && it[0] == name && it[1].isNotEmpty() }?.get(1)
}

/**
 * What a comment or like on the Audio tabs points at (Audio plan B7): a song on Nostr by its address, or a podcast
 * show or episode by its NIP-73 ID.
 *
 * - Song: NIP-22 root `A` = `kind:pubkey:d` (36787 / 31337); likes are NIP-25 kind 7 with an `a` tag.
 * - Podcast: NIP-22 root `I` = `podcast:item:guid:…` (or `podcast:guid:…` for a show); likes are NIP-25 kind 17 with
 *   `i`/`k` tags. Fountain writes kind 1 notes with the same `i` tag, so those are read too (we write 1111).
 *
 * iOS: Models/Audio/AudioComments.swift, the same rules.
 */
sealed class AudioCommentTarget {
    data class Track(val address: String) : AudioCommentTarget()
    data class Podcast(val id: PodcastId, val hint: String?) : AudioCommentTarget()

    /** The tag value comments and likes name: the address or the NIP-73 ID. */
    val value: String
        get() = when (this) {
            is Track -> address
            is Podcast -> id.value
        }

    /** The `k`/`K` value: the song's kind, or the NIP-73 kind. */
    val kindValue: String
        get() = when (this) {
            is Track -> address.substringBefore(':')
            is Podcast -> id.kind
        }

    /** The lowercase tag name that holds [value]: `a` or `i`. */
    val tagName: String get() = if (this is Track) "a" else "i"

    /** The song's author, for the `p`/`P` tags. */
    val author: String?
        get() = (this as? Track)?.address?.split(":", limit = 3)?.takeIf { it.size == 3 }?.get(1)?.lowercase()

    /** Fountain's kind 1 notes are only read for podcasts. */
    val readsNotes: Boolean get() = this is Podcast

    /** The like kind we write: 7 for a song event, 17 for external content. */
    val likeKind: Int get() = if (this is Track) REACTION_KIND else EXTERNAL_REACTION_KIND

    /**
     * Comments, replies, notes and likes, as relay filters (JSON). A reply to a comment names the item only in its
     * uppercase root tag, so that gets its own filter.
     */
    fun filters(limit: Int = 500): List<String> {
        val lowerKinds = buildList {
            if (readsNotes) add(NOTE_KIND)
            addAll(listOf(COMMENT_KIND, REACTION_KIND, EXTERNAL_REACTION_KIND))
        }
        val v = kotlinx.serialization.json.JsonPrimitive(value).toString()
        return listOf(
            """{"kinds":[${lowerKinds.joinToString(",")}],"#$tagName":[$v],"limit":$limit}""",
            """{"kinds":[$COMMENT_KIND],"#${tagName.uppercase()}":[$v],"limit":$limit}""",
        )
    }

    private fun valueTag(name: String, relayHint: String): List<String> = when (this) {
        is Track -> if (relayHint.isEmpty()) listOf(name, address) else listOf(name, address, relayHint)
        is Podcast -> if (hint.isNullOrEmpty()) listOf(name, id.value) else listOf(name, id.value, hint)
    }

    /** NIP-22 tags for a comment on the item, or a reply to [parent]. */
    fun commentTags(parent: AudioComment? = null, relayHint: String = ""): List<List<String>> = buildList {
        add(valueTag(tagName.uppercase(), relayHint))
        add(listOf("K", kindValue))
        author?.let { add(listOf("P", it)) }
        if (parent != null) {
            add(listOf("e", parent.id, relayHint, parent.pubkey))
            add(listOf("k", parent.kind.toString()))
            add(listOf("p", parent.pubkey))
        } else {
            add(valueTag(tagName, relayHint))
            add(listOf("k", kindValue))
            author?.let { add(listOf("p", it)) }
        }
    }

    /** NIP-25 tags for a like: `a`/`p`/`k` on a song (kind 7), `i`/`k` on a podcast item (kind 17). */
    fun likeTags(relayHint: String = ""): List<List<String>> = buildList {
        add(valueTag(tagName, relayHint))
        author?.let { add(listOf("p", it)) }
        add(listOf("k", kindValue))
    }

    companion object {
        const val COMMENT_KIND = 1111
        const val NOTE_KIND = 1
        const val REACTION_KIND = 7
        /** NIP-25 reaction to external content (a NIP-73 ID). */
        const val EXTERNAL_REACTION_KIND = 17

        /** A song's target, when the address is `kind:pubkey:d` with a 64-hex key. */
        fun track(address: String): AudioCommentTarget? {
            val parts = address.split(":", limit = 3)
            if (parts.size != 3 || parts[0].toIntOrNull() == null || parts[1].length != 64 ||
                !parts[1].all { it.isDigit() || it.lowercaseChar() in 'a'..'f' } || parts[2].isEmpty()
            ) return null
            return Track(address)
        }
    }
}

/** One comment, from a kind 1111 or (podcasts) a Fountain kind 1 note. */
data class AudioComment(
    val id: String,
    val pubkey: String,
    val kind: Int,
    val content: String,
    val createdAt: Long,
    /** The comment this one answers; null when it is on the item itself. */
    val parentId: String?,
)

/** What people say about one item: who liked it, and the comments with replies grouped under the comment they answer. */
data class AudioCommentTally(
    /** People, not reactions: one person liking twice is one like. */
    val likers: Set<String> = emptySet(),
    /** Comments on the item, newest first. */
    val comments: List<AudioComment> = emptyList(),
    /** Replies to each comment, oldest first, keyed by the comment's id. */
    val replies: Map<String, List<AudioComment>> = emptyMap(),
) {
    val commentCount: Int get() = comments.size + replies.values.sumOf { it.size }
}

object AudioComments {
    /** How far ahead of the clock an event may be dated: the newest show first, so a 2099 date would pin one on top. */
    const val MAX_FUTURE_SKEW = 600L
    /** Most comments shown on one item, newest kept. */
    const val MAX_SHOWN = 200

    /**
     * Sorts relay answers into likes and comments. Each event must really point at [target] (relays answer tag
     * filters loosely), its signer must pass the WoT gate (web or one hop out) and not be blocked, the mute list must
     * not hide it, it must not be boost-bot output, and a like must not be a dislike ("-"). Signatures are checked by
     * the fetch before this. iOS: AudioComments.tally.
     */
    fun tally(
        events: List<AudioEvent>,
        target: AudioCommentTarget,
        web: WebGate.Web,
        blocked: Set<String> = emptySet(),
        mutes: MuteRules = MuteRules.NONE,
        nowSec: Long = System.currentTimeMillis() / 1000,
    ): AudioCommentTally {
        val value = target.value
        val lower = target.tagName
        val upper = lower.uppercase()
        fun names(tag: String, tags: List<List<String>>) = tags.any { it.size >= 2 && it[0] == tag && it[1] == value }
        val latest = nowSec + MAX_FUTURE_SKEW
        val blockedLower = blocked.map { it.lowercase() }.toSet()

        val likers = mutableSetOf<String>()
        val seen = HashSet<String>()
        val found = mutableListOf<AudioComment>()
        for (e in events) {
            if (!seen.add(e.id) || e.createdAt > latest) continue
            val signer = e.pubkey.lowercase()
            if (signer in blockedLower && signer !in web.own) continue
            when (WebGate.judge(signer, web, WebGate.Reach.WEB_AND_LOOSE)) {
                WebGate.Verdict.INSIDE, WebGate.Verdict.LOOSE -> Unit
                else -> continue
            }
            if (mutes.hides(e.id, e.content, e.tags)) continue
            if (AudioSpamRules.isSpam(e)) continue
            val text = e.content.trim()
            when (e.kind) {
                AudioCommentTarget.REACTION_KIND, AudioCommentTarget.EXTERNAL_REACTION_KIND -> {
                    if (!names(lower, e.tags) || e.content == "-") continue
                    likers += signer
                }
                AudioCommentTarget.COMMENT_KIND -> {
                    if (!(names(upper, e.tags) || names(lower, e.tags)) || text.isEmpty()) continue
                    // Lowercase tags name the parent: the item, or a comment.
                    val parent = if (names(lower, e.tags)) null
                    else e.tags.firstOrNull { it.size >= 2 && it[0] == "e" }?.get(1)
                    found += AudioComment(e.id, signer, e.kind, text, e.createdAt, parent)
                }
                AudioCommentTarget.NOTE_KIND -> {
                    if (!target.readsNotes || !names(lower, e.tags) || text.isEmpty()) continue
                    // NIP-10: the reply-marked `e`, else the last unmarked one.
                    val eTags = e.tags.filter { it.size >= 2 && it[0] == "e" && (it.size < 4 || it[3] != "mention") }
                    val parent = (eTags.firstOrNull { it.size >= 4 && it[3] == "reply" } ?: eTags.lastOrNull())?.get(1)
                    found += AudioComment(e.id, signer, e.kind, text, e.createdAt, parent)
                }
                else -> continue
            }
        }

        // A reply whose parent we don't have shows as a comment of its own rather than vanishing.
        val ids = found.map { it.id }.toSet()
        val top = mutableListOf<AudioComment>()
        val replies = HashMap<String, MutableList<AudioComment>>()
        for (c in found) {
            val parent = c.parentId
            if (parent != null && parent != c.id && parent in ids) replies.getOrPut(parent) { mutableListOf() } += c
            else top += c
        }
        val newestFirst = compareByDescending<AudioComment> { it.createdAt }.thenByDescending { it.id }
        val oldestFirst = compareBy<AudioComment> { it.createdAt }.thenBy { it.id }
        return AudioCommentTally(
            likers = likers,
            comments = top.sortedWith(newestFirst).take(MAX_SHOWN),
            replies = replies.mapValues { it.value.sortedWith(oldestFirst) },
        )
    }
}
