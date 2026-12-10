package com.nostrvault.service

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject

/**
 * Splits a filter's `authors` into filters of at most [MAX_AUTHORS] each, all
 * sent in the same REQ.
 *
 * The feed used to send the whole follow list in one filter. Measured
 * 2026-12-10 on an account following 1,066 people: relay.btcforplebs.com sent
 * nothing in 30 s for one filter of 1,066 authors, and 4,791 notes in 3 s for
 * eleven filters of 100 in one REQ. All seven of that account's relays took
 * eleven filters in one REQ. `limit` applies to each filter (NIP-01), so a
 * busy relay also cuts each slice of the list later instead of the whole list
 * at the busiest authors' newest notes. Same rule on iOS and web.
 */
internal object FeedAuthorChunks {
    const val MAX_AUTHORS = 100

    private val json = Json { ignoreUnknownKeys = true }

    /** [filter] as one filter per slice of its authors; unchanged when it has [MAX_AUTHORS] or fewer. */
    fun split(filter: String): List<String> {
        val obj = try {
            json.parseToJsonElement(filter).jsonObject
        } catch (_: Exception) {
            return listOf(filter)
        }
        val authors = obj["authors"] as? JsonArray ?: return listOf(filter)
        if (authors.size <= MAX_AUTHORS) return listOf(filter)
        return authors.chunked(MAX_AUTHORS).map { slice ->
            JsonObject(obj + ("authors" to JsonArray(slice))).toString()
        }
    }

    /** Every filter of [filters], split. */
    fun splitAll(filters: List<String>): List<String> = filters.flatMap(::split)

    /** The authors of one filter, in order (empty when it names none). */
    fun authorsOf(filter: String): List<String> = try {
        (json.parseToJsonElement(filter).jsonObject["authors"]?.jsonArray ?: JsonArray(emptyList()))
            .mapNotNull { (it as? JsonPrimitive)?.content }
    } catch (_: Exception) {
        emptyList()
    }
}
