package com.nostrvault.data.model.groups

import com.nostrvault.ui.screens.dm.DMAttachment

/**
 * A reply in a group chat (NIP-C7, what Flotilla, Chachi and 0xchat read):
 * a kind 9 with `["q", <parent id>, <relay>, <parent pubkey>]`. On receive
 * an `e` tag marked `reply` (older clients) counts too.
 * Apple twin: Models/Groups/GroupReply.swift.
 */
object GroupReply {
    /** The tags a reply to [parentId] by [parentPubkey] adds: the `q`, and a `p` so its author hears of it (not for your own message). */
    fun tags(parentId: String, parentPubkey: String, relay: String, me: String): List<List<String>> {
        val tags = mutableListOf(listOf("q", parentId, relay, parentPubkey))
        if (!parentPubkey.equals(me, ignoreCase = true)) tags.add(listOf("p", parentPubkey))
        return tags
    }

    /** The id of the message [tags] reply to, if any: the first `q` with an event id, else an `e` marked `reply`. */
    fun parentId(tags: List<List<String>>): String? {
        tags.firstOrNull { it.size >= 2 && it[0] == "q" && isEventId(it[1]) }?.let { return it[1].lowercase() }
        tags.firstOrNull { it.size >= 4 && it[0] == "e" && it[3] == "reply" && isEventId(it[1]) }?.let { return it[1].lowercase() }
        return null
    }

    /** The parent's first line, short, for the strip on a reply and the bar over the box. */
    fun preview(text: String, limit: Int = 80): String {
        val split = DMAttachment.split(text, withVideos = true)
        val line = split.text.lineSequence().firstOrNull()?.trim().orEmpty()
        if (line.isEmpty()) return if (split.videos.isNotEmpty()) "Video" else if (split.images.isNotEmpty()) "Photo" else ""
        return if (line.length > limit) line.take(limit) + "…" else line
    }

    /** A `q` value can also be an `naddr` or a `kind:pubkey:d` address; only a 64-hex event id is a chat reply. */
    private fun isEventId(value: String): Boolean =
        value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
}
