package com.nostrvault.data.audio

/**
 * What an Audio zap is about (Audio plan B8): the song or the podcast show/episode the zap names next to the person
 * it pays, so clients that count zaps per item can find it.
 *
 * - Song on Nostr: `["a","kind:pubkey:d"]` (NIP-57 allows `a`).
 * - Podcast: NIP-73 `["i","podcast:item:guid:…",hint]` + `["k","podcast:item:guid"]` (what Fountain sends; receivers
 *   ignore tags they don't know).
 * - A comment's zap also names the comment with `e` (passed as the zap's note id).
 *
 * A Wavlake catalog song has no Nostr address, so its zap names only the artist. iOS: Models/Audio/AudioZapItem.swift.
 */
data class AudioZapItem(val target: AudioCommentTarget? = null, private val comment: String? = null) {
    /** The comment being zapped, when the zap is for a commenter. */
    val commentId: String? = comment?.takeIf { it.isNotEmpty() }

    /** Tags added to the kind 9734 zap request, after `p`/`relays`/`amount`/`e`/`a` and before `lnurl`. */
    val tags: List<List<String>>
        get() = when (target) {
            is AudioCommentTarget.Track -> listOf(listOf("a", target.address))
            is AudioCommentTarget.Podcast -> target.id.tags(target.hint)
            null -> emptyList()
        }

    /** What a second tap repeats, next to who is paid ([ZapRequestTags.pendingKey]): the comment, else the item. */
    val pendingItem: String?
        get() = if (commentId != null) null else target?.let { "${it.tagName}:${it.value}" }
}

/**
 * The tags of a kind 9734 zap request, in the order the app has always sent them: `p`, `relays`, `amount`, `e`, `a`
 * (stream/article), item tags, `lnurl` (left out when empty). iOS: ZapRequestTags.
 */
object ZapRequestTags {
    fun build(
        recipient: String,
        relays: List<String>,
        amountMsat: Long,
        noteId: String,
        addressTag: String?,
        addressRelay: String,
        itemTags: List<List<String>>,
        lnurl: String,
    ): List<List<String>> {
        val tags = mutableListOf(listOf("p", recipient), listOf("relays") + relays, listOf("amount", amountMsat.toString()))
        if (noteId.isNotEmpty()) tags += listOf("e", noteId)
        if (!addressTag.isNullOrEmpty()) tags += listOf("a", addressTag, addressRelay)
        // An item `a` never doubles a stream's own `a`.
        val present = tags.filter { it.size > 1 }.map { it[0] + "\u0000" + it[1] }.toMutableSet()
        for (tag in itemTags) if (tag.size > 1 && present.add(tag[0] + "\u0000" + tag[1])) tags += tag
        val value = lnurl.removePrefix("lnurl:").removePrefix("LNURL:")
        if (value.isNotEmpty()) tags += listOf("lnurl", value)
        return tags
    }

    /**
     * The pending-zap key: the note, else the item and who is paid, else the person. The people a song's zap is split
     * between are zapped at once for the same item, so without the person each would count as a repeat of the first.
     * iOS: ZapPendingGuard.key.
     */
    fun pendingKey(noteId: String, item: String?, recipient: String): String =
        noteId.ifEmpty { item?.let { "i:$it|${recipient.lowercase()}" } ?: "p:$recipient" }
}

/** Who an Audio zap pays. iOS: AudioZapRecipient. */
object AudioZapRecipient {
    /** The hex key of an npub a feed names for its podcaster, when well formed. A claim by the feed, never verified. */
    fun podcasterHex(npub: String?): String? = npub?.let { com.nostrvault.relay.HavenBridge.decodeNpub(it.trim()) }
}
