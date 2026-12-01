package com.nostrvault.data.podcast

import com.nostrvault.util.findAllOnce
import java.net.URI

/**
 * Drops the boost-bot and junk notes that make up most podcast talk on
 * relays (design §6: in the newest 500 kind 1 notes on relay.fountain.fm,
 * BoostMeBitch, BoostMeBuddy and Boostr_Bot wrote 185). The WoT gate removes
 * most of them; this catches the ones a follow runs.
 * Apple twin: PodcastSpamFilter.swift.
 */
object PodcastSpamFilter {
    /** `client` tag names (lowercased, letters and digits only) treated as bots. */
    val BOT_CLIENTS = setOf(
        "boostmebitch", "boostmebuddy", "boostrbot", "bullishboosts", "onlyboosts",
        "localbitcoiners",
    )

    /** Any client whose name says "boost" is a boost relay, not a person talking. */
    fun isBotClient(client: String): Boolean {
        val key = client.lowercase().filter { it.isLetterOrDigit() }
        return key in BOT_CLIENTS || key.contains("boost")
    }

    /** A GUID made of one repeated character (`ffff…`, `gggg…`) is a fake. */
    fun isFakeGuid(guid: String): Boolean {
        val body = guid.lowercase().filter { it != '-' }
        return body.length >= 8 && body.toSet().size <= 1
    }

    /** Hosts that only ever appear in junk `r` tags. */
    val JUNK_HOSTS = setOf("example.com", "www.example.com", "localhost")

    /** Whether a kind 1 note is bot output rather than a person's words. */
    fun isSpam(event: PodcastDiscoveryEvent): Boolean {
        event.value("client")?.let { if (isBotClient(it)) return true }
        val rs = event.tags.filter { it.size >= 2 && it[0] == "r" }.map { it[1] }
        return rs.isNotEmpty() && rs.all(::isJunkUrl)
    }

    fun isJunkUrl(s: String): Boolean {
        val host = hostOf(s) ?: return true
        return host in JUNK_HOSTS
    }

    internal fun hostOf(s: String): String? =
        runCatching { URI(s.trim()).host }.getOrNull()?.lowercase()?.takeIf { it.isNotEmpty() }
}

/**
 * Picks out the links that look like a podcast's RSS feed. Only a hint: B6
 * fetches the URL and keeps it only if [PodcastFeedParser] reads a channel.
 */
object PodcastFeedLink {
    private val linkPattern = Regex("""https?://[^\s<>"'\)\]]+""", RegexOption.IGNORE_CASE)

    /** Path names a feed usually ends in. */
    private val feedNames = setOf("rss", "feed", "rss.xml", "feed.xml", "podcast.xml", "podcast", "itunes.xml")
    private val audioEnds = listOf(".mp3", ".m4a", ".mp4", ".ogg", ".opus", ".wav", ".aac")

    /** The URL as written minus its fragment when [s] looks like a feed, else null. */
    fun feedUrl(s: String): String? {
        val raw = s.trim().trimEnd('.', ',', ';', ':', '!', '?')
        val uri = runCatching { URI(raw) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase()
        if (scheme != "https" && scheme != "http") return null
        val host = uri.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        if (host in PodcastSpamFilter.JUNK_HOSTS) return null
        val path = (uri.rawPath ?: "").lowercase()
        val last = path.split('/').lastOrNull { it.isNotEmpty() } ?: ""
        val looksLikeFeed = host.startsWith("feed.") || host.startsWith("feeds.") || host.startsWith("rss.") ||
            last in feedNames || last.endsWith(".rss") || last.endsWith(".xml") ||
            path.contains("/rss/") || path.contains("/feed/")
        if (!looksLikeFeed) return null
        // An episode file on a feed host is not the feed.
        if (audioEnds.any { last.endsWith(it) }) return null
        return raw.substringBefore('#')
    }

    /** Feed-looking URLs in an event: its `r` tags, then links in its text. */
    fun feedUrls(event: PodcastDiscoveryEvent): List<String> {
        val out = mutableListOf<String>()
        for (tag in event.tags) {
            if (tag.size < 2 || tag[0] != "r") continue
            feedUrl(tag[1])?.let { if (it !in out) out.add(it) }
        }
        for (m in linkPattern.findAllOnce(event.content)) {
            feedUrl(m.value)?.let { if (it !in out) out.add(it) }
        }
        return out
    }
}
