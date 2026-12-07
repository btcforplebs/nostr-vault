package com.nostrvault.util

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import java.net.URI
import java.net.URLEncoder

/**
 * A YouTube link, read without touching the network (iOS/web: YouTubeLink). The card builds the thumbnail from
 * the video ID on i.ytimg.com and asks youtube.com/oembed for the title, instead of scraping the watch page
 * (50 KB of HTML, and an EU consent page instead of OpenGraph for some viewers).
 */
object YouTubeLink {
    private val ID = Regex("^[A-Za-z0-9_-]{11}$")
    private val WATCH_HOSTS = setOf("youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com")
    private val EMBED_HOSTS = setOf("youtube-nocookie.com", "www.youtube-nocookie.com")
    private val PATH_PREFIXES = listOf("/shorts/", "/live/", "/embed/")

    /** The 11-character video ID, or null when [url] is not a YouTube video link. */
    fun videoId(url: String): String? {
        val uri = try { URI(url.trim()) } catch (_: Exception) { return null }
        val scheme = uri.scheme?.lowercase()
        if (scheme != "https" && scheme != "http") return null
        val host = uri.host?.lowercase() ?: return null
        val path = uri.rawPath.orEmpty()
        val candidate = when {
            host == "youtu.be" -> path.removePrefix("/").substringBefore('/')
            host in WATCH_HOSTS && path.trimEnd('/') == "/watch" -> queryParam(uri.rawQuery, "v")
            host in WATCH_HOSTS || host in EMBED_HOSTS ->
                PATH_PREFIXES.firstOrNull { path.startsWith(it) }?.let { path.removePrefix(it).substringBefore('/') }
            else -> null
        } ?: return null
        return candidate.takeIf { ID.matches(it) }
    }

    /** A Shorts link: same 16:9 card, with a "Shorts" label. */
    fun isShorts(url: String): Boolean =
        videoId(url) != null && (try { URI(url.trim()).rawPath.orEmpty() } catch (_: Exception) { "" }).startsWith("/shorts/")

    /** 480×360 frame (letterboxed 4:3), shown cropped to 16:9. maxresdefault 404s on many videos. */
    fun thumbnailUrl(id: String): String = "https://i.ytimg.com/vi/$id/hqdefault.jpg"

    /** The canonical watch page, for oEmbed and for the tap. */
    fun watchUrl(id: String): String = "https://www.youtube.com/watch?v=$id"

    fun oembedUrl(id: String): String =
        "https://www.youtube.com/oembed?url=" + URLEncoder.encode(watchUrl(id), "UTF-8") + "&format=json"

    data class Oembed(val title: String?, val author: String?)

    private val json = Json { ignoreUnknownKeys = true; isLenient = true }

    /** Title and channel from an oEmbed reply; null when it is not a JSON object. */
    fun parseOembed(body: String): Oembed? = try {
        val obj = json.parseToJsonElement(body) as? JsonObject ?: return null
        fun field(name: String) = (obj[name]?.jsonPrimitive?.contentOrNull)?.trim()?.takeIf { it.isNotEmpty() }
        Oembed(field("title"), field("author_name"))
    } catch (_: Exception) {
        null
    }

    private fun queryParam(rawQuery: String?, name: String): String? =
        rawQuery?.split('&')?.firstNotNullOfOrNull { part ->
            val key = part.substringBefore('=')
            if (key == name && part.contains('=')) part.substringAfter('=') else null
        }
}
