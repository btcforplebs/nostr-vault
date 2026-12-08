package com.nostrvault.service

import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.ReactionBurst
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Emoji reactions on a livestream (voice room plan §5b): public kind 7 on
 * the stream's address, the NIP-25 a/p/k shape zap.stream counts and
 * Nests-style clients float. Read with a REQ of its own on the chat's
 * sockets, never mixed into the chat's, so a burst of hearts can't push chat
 * lines out of its limit. The burst rules are [ReactionBurst]. A stream is
 * public already: a kind 7 says you were watching, as a 1311 line does.
 * Web twin: `readers/live-reactions.js`.
 */
object LiveReactions {
    const val KIND = 7
    /** How far back the reaction REQ starts, and how far from now a reaction's time may be, in seconds. */
    const val SLACK_S = 60L
    /** The most the first answer brings back: only the last 10 s ever float. */
    const val LIMIT = 50

    private val HEX64 = Regex("[0-9a-f]{64}")

    /** The stream's reactions from [since] (unix seconds), newest 50 at most. */
    fun req(subId: String, address: String, since: Long): String =
        """["REQ","$subId",{"kinds":[$KIND],"#a":["${address.replace("\"", "")}"],"since":$since,"limit":$LIMIT}]"""

    /**
     * A reaction from a relay message, or null: another sub, not kind 7, not
     * for this stream (its exact `a`), more than 60 s from [nowS], older than
     * 10 s (not yours: it would never float, so its signature isn't checked),
     * not exactly one emoji, or not signed by who it says ([verify]).
     * An id [seen] already (another relay sent it first) skips the signature
     * check. Blocked and muted people are dropped by the caller.
     */
    fun parse(
        raw: String, subId: String, address: String, nowS: Long, me: String?,
        seen: (String) -> Boolean = { false }, verify: (String) -> Boolean,
    ): ReactionBurst.Arrival? =
        runCatching {
            val array = Json.parseToJsonElement(raw) as? JsonArray ?: return null
            if (array.size < 3 || array[0].jsonPrimitive.content != "EVENT" || array[1].jsonPrimitive.content != subId) return null
            val ev = array[2].jsonObject
            if (ev["kind"]?.jsonPrimitive?.content?.toIntOrNull() != KIND) return null
            val id = ev["id"]?.jsonPrimitive?.content ?: return null
            val pubkey = ev["pubkey"]?.jsonPrimitive?.content ?: return null
            val createdAt = ev["created_at"]?.jsonPrimitive?.content?.toLongOrNull() ?: return null
            if (!HEX64.matches(id) || !HEX64.matches(pubkey) || seen(id)) return null
            val tags = ev["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.content } }.orEmpty()
            if (tags.none { it.size >= 2 && it[0] == "a" && it[1] == address }) return null
            if (kotlin.math.abs(nowS - createdAt) > SLACK_S) return null
            val mine = me != null && pubkey == me
            if (!mine && nowS - createdAt > ReactionBurst.BACKLOG_MS / 1000) return null
            val emoji = ReactionBurst.oneEmoji(ev["content"]?.jsonPrimitive?.content)
            if (emoji.isEmpty() || !verify(ev.toString())) return null
            ReactionBurst.Arrival(id, pubkey, emoji, createdAt * 1000, mine)
        }.getOrNull()

    /** The kind 7's tags: plain signed, no proof of work (a 2 s mine per tap kills a quick reaction). */
    fun tags(stream: LiveStream, relay: String): List<List<String>> =
        listOf(listOf("a", stream.address, relay)) +
            (if (stream.hostPubkey.isNotEmpty()) listOf(listOf("p", stream.hostPubkey)) else emptyList()) +
            listOf(listOf("k", LiveStream.KIND.toString()))
}
