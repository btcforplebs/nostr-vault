package com.nostrvault.service.groups

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.net.HttpURLConnection
import java.net.URL

/**
 * A group relay's own key, from its NIP-11 document (`self`, else `pubkey`).
 * Group metadata (39000-39002) and "put user" (9000) count only when this key
 * or an admin it lists signed them; anyone can store an event with the right
 * `d`/`h` tag on a relay (Tron, #2946 should-fix 3).
 */
internal object GroupRelayIdentity {
    private const val TIMEOUT_MS = 8_000

    private const val MAX_BYTES = 64 * 1024

    /**
     * Blocking: call off the main thread. The key; "" when the relay answered
     * but gives none (that is final); null when it couldn't be asked (ask again).
     * [onDocument] gets the whole document, for the relay's name and picture (RelayPageStore).
     */
    fun fetch(relayUrl: String, onDocument: (String) -> Unit = {}): String? = runCatching {
        val http = when {
            relayUrl.startsWith("wss://", ignoreCase = true) -> "https://" + relayUrl.substring(6)
            relayUrl.startsWith("ws://", ignoreCase = true) -> "http://" + relayUrl.substring(5)
            else -> return null
        }
        val conn = URL(http).openConnection() as HttpURLConnection
        try {
            conn.connectTimeout = TIMEOUT_MS
            conn.readTimeout = TIMEOUT_MS
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("Accept", "application/nostr+json")
            val code = conn.responseCode
            if (code >= 500) return null
            if (code != 200) return ""
            // Never more than 64 KB in memory: an endless body must not run the app out of memory (Tron, #2946 A).
            val body = conn.inputStream.use { readCapped(it) } ?: return ""
            onDocument(body)
            keyOf(body).orEmpty()
        } finally {
            conn.disconnect()
        }
    }.getOrNull()

    /** Up to [MAX_BYTES] of [input]; null when it is longer (not a NIP-11 document). */
    fun readCapped(input: java.io.InputStream): String? {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(8 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            if (out.size() + n > MAX_BYTES) return null
            out.write(buf, 0, n)
        }
        return out.toByteArray().decodeToString()
    }

    /** The relay's key from a NIP-11 body: `self` (the NIP-29 field) first, then `pubkey`. */
    fun keyOf(nip11: String): String? {
        val obj = runCatching { Json.parseToJsonElement(nip11) as? JsonObject }.getOrNull() ?: return null
        return listOf("self", "pubkey")
            .mapNotNull { (obj[it] as? JsonPrimitive)?.takeIf { p -> p.isString }?.content?.lowercase() }
            .firstOrNull { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
    }
}
