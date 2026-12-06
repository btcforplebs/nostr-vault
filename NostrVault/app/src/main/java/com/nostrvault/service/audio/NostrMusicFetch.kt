package com.nostrvault.service.audio

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull

/**
 * How the Music tab reads songs from one relay (gruuv fit, RESEARCH NV_GRUUV_FIT_2026_12_05). One ask used to stop at
 * 500 events shared by every author on it, so a bulk uploader (1,191 songs) crowded everyone else out. Now each ask
 * pages back with `until` while a full page still brings new events, up to [MAX_PAGES]. Follows whose own relays had
 * no songs at all are asked once more on [FALLBACK_RELAY], by author only (never a global catalogue).
 * Web: nostr-music.js followsSongs.
 */
object NostrMusicFetch {
    const val PAGE = 500
    const val MAX_PAGES = 8
    const val FALLBACK_RELAY = "wss://drops.basspistol.org"

    fun filter(kinds: List<Int>, authors: List<String>, limit: Int, until: Long? = null): String =
        """{"kinds":[${kinds.joinToString(",")}],"authors":[${authors.joinToString(",") { "\"$it\"" }}],"limit":$limit""" +
            (until?.let { ""","until":$it""" } ?: "") + "}"

    /** Every event [ask] gives for [kinds] by [authors], paging back with `until`; deduped by id. */
    suspend fun paged(
        kinds: List<Int>,
        authors: List<String>,
        limit: Int = PAGE,
        maxPages: Int = MAX_PAGES,
        ask: suspend (filter: String) -> List<JsonObject>,
    ): List<JsonObject> {
        val seen = LinkedHashMap<String, JsonObject>()
        var until: Long? = null
        repeat(maxPages) {
            val page = ask(filter(kinds, authors, limit, until))
            var fresh = 0
            for (ev in page) {
                val id = (ev["id"] as? JsonPrimitive)?.contentOrNull ?: continue
                if (seen.putIfAbsent(id, ev) == null) fresh++
            }
            if (page.size < limit || fresh == 0) return seen.values.toList()
            until = page.mapNotNull { (it["created_at"] as? JsonPrimitive)?.longOrNull }.minOrNull() ?: return seen.values.toList()
        }
        return seen.values.toList()
    }

    /** The [authors] none of [events] came from: asked again on [FALLBACK_RELAY]. */
    fun silentAuthors(authors: Collection<String>, events: List<JsonObject>): List<String> {
        val heard = events.mapNotNull { (it["pubkey"] as? JsonPrimitive)?.contentOrNull?.lowercase() }.toSet()
        return authors.filter { it.lowercase() !in heard }.distinct()
    }
}
