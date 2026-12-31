package com.nostrvault.service

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * A wallet error's words, short enough for a pill. Zeus passes on what its
 * mint said, wrapped: `Http transport error Some(429): {"detail":"Rate limit
 * exceeded."}` reads "Rate limit exceeded". Apple twin: same rules (Tidy).
 */
object WalletWords {
    /** Longest the words may be on a pill; longer ones are cut with "…". */
    const val MAX = 80

    fun of(e: NWCWalletException): String = clean(e.message.orEmpty()).ifBlank { e.code }

    internal fun clean(raw: String): String {
        val inner = jsonReason(raw) ?: raw
        val words = inner.replace(Regex("\\s+"), " ").trim().trimEnd('.').trim()
        return if (words.length <= MAX) words else words.take(MAX - 1).trimEnd() + "…"
    }

    /** The detail/message/error string of the first JSON object in [raw], if there is one. */
    private fun jsonReason(raw: String): String? {
        val start = raw.indexOf('{')
        val end = raw.lastIndexOf('}')
        if (start < 0 || end <= start) return null
        val obj = runCatching { Json.parseToJsonElement(raw.substring(start, end + 1)) as? JsonObject }.getOrNull() ?: return null
        return listOf("detail", "message", "error", "reason").firstNotNullOfOrNull { key ->
            (obj[key] as? JsonPrimitive)?.takeIf { it.isString }?.content?.takeIf { it.isNotBlank() }
        }
    }
}
