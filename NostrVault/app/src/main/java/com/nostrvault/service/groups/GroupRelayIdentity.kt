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

    /** Blocking: call off the main thread. Null when the relay doesn't say. */
    fun fetch(relayUrl: String): String? = runCatching {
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
            if (conn.responseCode != 200) return null
            val body = conn.inputStream.use { it.readBytes().take(64 * 1024).toByteArray().decodeToString() }
            keyOf(body)
        } finally {
            conn.disconnect()
        }
    }.getOrNull()

    /** The relay's key from a NIP-11 body: `self` (the NIP-29 field) first, then `pubkey`. */
    fun keyOf(nip11: String): String? {
        val obj = runCatching { Json.parseToJsonElement(nip11) as? JsonObject }.getOrNull() ?: return null
        return listOf("self", "pubkey")
            .mapNotNull { (obj[it] as? JsonPrimitive)?.takeIf { p -> p.isString }?.content?.lowercase() }
            .firstOrNull { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
    }
}
