package com.nostrvault.util

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.security.MessageDigest

/**
 * The NIP-01 id of an event: sha256 of `[0, pubkey, created_at, kind, tags, content]`. A NIP-17
 * rumor is never signed and often carries no id, but a reaction names the message by exactly this
 * id, so it is worked out from the rumor's own fields rather than trusted from an `id` it claims.
 */
object NostrEventId {
    fun of(pubkey: String, createdAt: Long, kind: Int, tags: List<List<String>>, content: String): String {
        val array = JsonArray(listOf(
            JsonPrimitive(0),
            JsonPrimitive(pubkey),
            JsonPrimitive(createdAt),
            JsonPrimitive(kind),
            JsonArray(tags.map { tag -> JsonArray(tag.map(::JsonPrimitive)) }),
            JsonPrimitive(content),
        ))
        val digest = MessageDigest.getInstance("SHA-256").digest(array.toString().toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    /** [of] for an event or rumor object; null when a field is missing. */
    fun of(event: JsonObject): String? {
        val pubkey = (event["pubkey"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        val createdAt = (event["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
        val kind = (event["kind"] as? JsonPrimitive)?.intOrNull ?: return null
        val content = (event["content"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        val tags = runCatching {
            (event["tags"] as? JsonArray)?.map { t -> t.jsonArray.map { it.jsonPrimitive.content } }
        }.getOrNull() ?: return null
        return of(pubkey, createdAt, kind, tags, content)
    }
}
