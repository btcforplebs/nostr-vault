package com.nostrvault.data.model

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.net.URI
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom

/**
 * Emoji reactions inside a group voice room, as NIP-29 "Reactions in AV
 * spaces" puts them (btcforplebs/nips#1): a reliable LiveKit data message
 * to the whole room on topic `nostr.reaction`, nothing signed or stored.
 *
 * Payload: `{"t":"react","e":"🔥","n":"<nonce>"}`, and for a NIP-30 custom
 * emoji `e` = `:<shortcode>:` plus
 * `"custom":{"shortcode":..,"url":"https://..","set":"30030:<pk>:<d>"}`.
 * The sender is the packet's LiveKit identity, never the payload.
 *
 * Read too: `edufeed.call` (the same payload, where it started) and our old
 * `nv.reaction` (`{"e":..}`, no nonce). Until Apple and web read
 * `nostr.reaction`, every plain emoji also goes out on `nv.reaction` with the
 * same nonce ([encodeLegacy]); a reader of both drops the second by sender +
 * nonce. Pure; [com.nostrvault.service.groups.GroupVoiceService] sends and
 * receives.
 */
object ReactionWire {
    const val TOPIC = "nostr.reaction"
    const val LEGACY_TOPIC = "nv.reaction"
    const val EDUFEED_TOPIC = "edufeed.call"
    val READ_TOPICS = setOf(TOPIC, LEGACY_TOPIC, EDUFEED_TOPIC)

    /** A custom emoji's 1024-char link fits; anything bigger isn't a reaction. */
    const val MAX_BYTES = 2_048
    /** What old Apple / web / Android readers of `nv.reaction` accept. */
    const val LEGACY_MAX_BYTES = 64
    const val NONCE_LEN = 12
    const val NONCE_MAX = 32
    const val URL_MAX = 1_024

    private val SHORTCODE = Regex("^[A-Za-z0-9_-]{1,64}$")
    private val SET_ADDRESS = Regex("^30030:[0-9a-f]{64}:.{0,256}$")
    private const val ALPHABET = "abcdefghijklmnopqrstuvwxyz0123456789"
    private val random = SecureRandom()

    data class Custom(val shortcode: String, val url: String, val set: String? = null)

    /** One reaction off the wire. [nonce] is null only for an old `nv.reaction` sender. */
    data class Reaction(val emoji: String, val nonce: String?, val custom: Custom? = null)

    /** A fresh nonce, unique per reaction. */
    fun nonce(): String = buildString(NONCE_LEN) { repeat(NONCE_LEN) { append(ALPHABET[random.nextInt(ALPHABET.length)]) } }

    /** A custom emoji that follows the rules (shortcode pattern, https link up to 1024, a 30030 set address), else null. */
    fun custom(shortcode: String?, url: String?, set: String? = null): Custom? {
        if (shortcode == null || !SHORTCODE.matches(shortcode)) return null
        if (url == null || url.length > URL_MAX) return null
        val uri = runCatching { URI(url) }.getOrNull() ?: return null
        if (!uri.scheme.equals("https", ignoreCase = true) || uri.host.isNullOrEmpty()) return null
        if (set != null && !SET_ADDRESS.matches(set)) return null
        return Custom(shortcode, url, set)
    }

    /** The bytes for `nostr.reaction`, or null for anything that isn't one emoji or a valid custom one. */
    fun encode(emoji: String, nonce: String, custom: Custom? = null): ByteArray? {
        if (nonce.isEmpty() || nonce.length > NONCE_MAX) return null
        val fields = LinkedHashMap<String, kotlinx.serialization.json.JsonElement>()
        fields["t"] = JsonPrimitive("react")
        if (custom != null) {
            val c = custom(custom.shortcode, custom.url, custom.set) ?: return null
            fields["e"] = JsonPrimitive(":${c.shortcode}:")
            fields["n"] = JsonPrimitive(nonce)
            fields["custom"] = JsonObject(
                buildMap {
                    put("shortcode", JsonPrimitive(c.shortcode))
                    put("url", JsonPrimitive(c.url))
                    if (c.set != null) put("set", JsonPrimitive(c.set))
                },
            )
        } else {
            val e = ReactionBurst.oneEmoji(emoji).ifEmpty { return null }
            fields["e"] = JsonPrimitive(e)
            fields["n"] = JsonPrimitive(nonce)
        }
        return JsonObject(fields).toString().toByteArray(Charsets.UTF_8).takeIf { it.size <= MAX_BYTES }
    }

    /**
     * The same reaction for old `nv.reaction` readers (they read only `e`,
     * up to 64 bytes), or null: a custom emoji, or too long for them.
     */
    fun encodeLegacy(emoji: String, nonce: String): ByteArray? =
        encode(emoji, nonce)?.takeIf { it.size <= LEGACY_MAX_BYTES }

    /**
     * A received packet's reaction, or null: another topic, too big, not
     * UTF-8 JSON, an unknown `t`, a bad nonce, not one emoji, or a custom
     * emoji that breaks the rules.
     */
    fun decode(payload: ByteArray?, topic: String?): Reaction? {
        if (topic == null || topic !in READ_TOPICS || payload == null) return null
        val legacy = topic == LEGACY_TOPIC
        if (payload.size > (if (legacy) LEGACY_MAX_BYTES else MAX_BYTES)) return null
        val text = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(payload)).toString()
        } catch (_: CharacterCodingException) {
            return null
        }
        val obj = runCatching { Json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return null
        fun str(o: JsonObject, k: String): String? =
            runCatching { o[k]?.jsonPrimitive?.takeIf { it.isString }?.content }.getOrNull()
        val n = str(obj, "n")
        val nonceOk = n != null && n.isNotEmpty() && n.length <= NONCE_MAX
        if (legacy) {
            // Old senders: {"e"} only. Our own copies carry t + n, so they fold into the nostr.reaction one.
            val e = ReactionBurst.oneEmoji(str(obj, "e")).ifEmpty { return null }
            return Reaction(e, n.takeIf { nonceOk })
        }
        if (str(obj, "t") != "react" || !nonceOk) return null
        val e = str(obj, "e") ?: return null
        val c = obj["custom"]
        if (c != null) {
            val co = runCatching { c.jsonObject }.getOrNull() ?: return null
            val custom = custom(str(co, "shortcode"), str(co, "url"), if (co.containsKey("set")) (str(co, "set") ?: return null) else null) ?: return null
            if (e != ":${custom.shortcode}:") return null
            return Reaction(e, n, custom)
        }
        return ReactionBurst.oneEmoji(e).ifEmpty { null }?.let { Reaction(it, n) }
    }
}
