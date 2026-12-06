package com.nostrvault.service.audio

/**
 * A playlist or album set posted on Nostr: kind 34139, as gruuv and Sunami write it (gruuv fit item 4,
 * RESEARCH NV_GRUUV_FIT_2026_12_05). Its songs are its ordered `a` tags pointing at 36787/31337 addresses.
 * Soft-deleted ones (a bare `["deleted"]` tag) are kept through parsing so the newest version wins, then dropped
 * by [latest]. Web: nostr-playlists.js. iOS: NostrPlaylist.swift.
 */
data class NostrPlaylist(
    val eventId: String,
    val pubkey: String,
    val d: String,
    val createdAt: Long,
    val title: String,
    val description: String?,
    val imageUrl: String?,
    /** Song addresses (`kind:pubkey:d`, pubkey lowercase), in the playlist's order, each once. */
    val refs: List<String>,
    val deleted: Boolean = false,
) {
    val address: String get() = "$KIND:$pubkey:$d"

    companion object {
        const val KIND = 34139

        /** Null without a `d`, a title, or any song address. */
        fun parse(kind: Int, eventId: String, pubkey: String, createdAt: Long, tags: List<List<String>>, content: String = ""): NostrPlaylist? {
            if (kind != KIND) return null
            fun first(name: String): String? =
                tags.firstOrNull { it.size >= 2 && it[0] == name && it[1].isNotBlank() }?.get(1)?.trim()
            val d = first("d") ?: return null
            val title = first("title") ?: first("name") ?: return null
            val refs = tags.filter { it.size >= 2 && it[0] == "a" }.mapNotNull { songAddress(it[1]) }.distinct()
            if (refs.isEmpty()) return null
            val image = first("image")?.takeIf { it.startsWith("https://") || it.startsWith("http://") }
            return NostrPlaylist(
                eventId = eventId, pubkey = pubkey.lowercase(), d = d, createdAt = createdAt, title = title,
                description = first("description") ?: first("summary") ?: content.trim().takeIf { it.isNotEmpty() },
                imageUrl = image, refs = refs, deleted = tags.any { it.firstOrNull() == "deleted" },
            )
        }

        /** `36787:<64 hex>:<d>` or `31337:…`, pubkey lowercased; else null. */
        fun songAddress(raw: String): String? {
            val parts = raw.trim().split(":", limit = 3)
            if (parts.size != 3 || parts[0].toIntOrNull() !in NostrTrack.KINDS || parts[2].isEmpty()) return null
            val pk = parts[1].lowercase()
            if (pk.length != 64 || !pk.all { it in '0'..'9' || it in 'a'..'f' }) return null
            return "${parts[0]}:$pk:${parts[2]}"
        }

        /** The newest version of each address, minus soft-deleted ones, newest first. */
        fun latest(lists: List<NostrPlaylist>): List<NostrPlaylist> =
            lists.groupBy { it.address }
                .map { (_, v) -> v.maxWith(compareBy<NostrPlaylist> { it.createdAt }.thenByDescending { it.eventId }) }
                .filter { !it.deleted }
                .sortedWith(compareByDescending<NostrPlaylist> { it.createdAt }.thenBy { it.eventId })

        /** The playlist's songs in its order, from [songs] (by address); missing ones are left out. */
        fun songs(list: NostrPlaylist, songs: Collection<NostrTrack>): List<NostrTrack> {
            val by = songs.associateBy { it.address }
            return list.refs.mapNotNull { by[it] }
        }

        /** The refs [songs] does not cover, grouped by author: pubkey -> `d` values, to ask for by authors + #d. */
        fun missing(list: NostrPlaylist, songs: Collection<NostrTrack>): Map<String, List<String>> {
            val have = songs.map { it.address }.toSet()
            return list.refs.filter { it !in have }.groupBy({ it.split(":", limit = 3)[1] }, { it.split(":", limit = 3)[2] })
        }
    }
}
