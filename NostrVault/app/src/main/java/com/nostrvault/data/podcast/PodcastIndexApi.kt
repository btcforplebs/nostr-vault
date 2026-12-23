package com.nostrvault.data.podcast

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.security.MessageDigest

/**
 * The pure parts of Podcast Index's API (api.podcastindex.org), used only to
 * find a show's feed from a boost note's `podcast:guid` when the note links no
 * page that names it (Logen 2026-12-19). The network part is [PodcastIndexClient].
 * Docs: https://podcastindex-org.github.io/docs-api/ . Apple twin: PodcastIndexAPI.swift.
 */
object PodcastIndexApi {
    const val BASE = "https://api.podcastindex.org/api/1.0"

    data class Credentials(val key: String, val secret: String) {
        companion object {
            /** Both set, or null. An unfilled build setting arrives empty or as a placeholder. */
            fun of(key: String?, secret: String?): Credentials? {
                val k = key.orEmpty().trim()
                val s = secret.orEmpty().trim()
                if (k.isEmpty() || s.isEmpty() || k.startsWith("$(") || s.startsWith("$(") ||
                    k.contains("REPLACE_ME") || s.contains("REPLACE_ME")
                ) return null
                return Credentials(k, s)
            }
        }
    }

    /** `podcasts/byguid?guid=…`. Null for a GUID that isn't one: only ASCII letters, digits and dashes are sent. */
    fun byGuidUrl(guid: String): String? {
        val g = guid.trim()
        if (g.isEmpty() || g.length > 128 || !g.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' }) return null
        return "$BASE/podcasts/byguid?guid=$g"
    }

    /** The four headers every call carries: the key, the time, and `Authorization` = hex SHA-1 of key + secret + time. */
    fun headers(c: Credentials, nowSeconds: Long, userAgent: String): Map<String, String> {
        val date = nowSeconds.toString()
        val digest = MessageDigest.getInstance("SHA-1").digest((c.key + c.secret + date).toByteArray(Charsets.UTF_8))
        return mapOf(
            "User-Agent" to userAgent,
            "X-Auth-Key" to c.key,
            "X-Auth-Date" to date,
            "Authorization" to digest.joinToString("") { "%02x".format(it) },
        )
    }

    /** What `byguid` says about a show. */
    data class Show(val feedUrl: String, val title: String?, val artworkUrl: String?)

    /** The show in a `byguid` reply, only when the index files it under the GUID asked for and its feed is https. */
    fun show(reply: String, guid: String): Show? {
        val root = runCatching { Json.parseToJsonElement(reply) as? JsonObject }.getOrNull() ?: return null
        val feed = root["feed"] as? JsonObject ?: return null
        fun str(key: String) = (feed[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
        val url = str("url")?.let(BoostNote::httpsUrl) ?: return null
        val filed = str("podcastGuid") ?: return null
        if (filed.lowercase() != guid.trim().lowercase()) return null
        val art = listOfNotNull(str("artwork"), str("image")).firstNotNullOfOrNull(BoostNote::httpsUrl)
        val title = str("title")?.trim()?.ifEmpty { null }
        return Show(url.trim(), title, art?.trim())
    }
}
