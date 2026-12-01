package com.nostrvault.data.podcast

import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler
import java.io.ByteArrayInputStream
import java.io.StringReader
import java.time.OffsetDateTime
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.util.Locale
import javax.xml.parsers.SAXParserFactory

/**
 * Reads one show's RSS feed into a [PodcastFeed], on the device, with the
 * platform SAX parser (no network, no third-party code; the same parser
 * runs in JVM tests, where `XmlPullParser` is only a stub). Namespaces are
 * matched by URI, so a feed that binds iTunes to an odd prefix still reads.
 * External entities are never resolved. Apple twin: PodcastFeedParser.swift.
 */
object PodcastFeedParser {
    /** Feeds bigger than this are refused rather than parsed. */
    const val MAX_FEED_BYTES = 32 shl 20

    /** Null when the data is too big, not XML, or has no `<channel>`. */
    fun parse(data: ByteArray, feedUrl: String? = null): PodcastFeed? {
        if (data.size > MAX_FEED_BYTES) return null
        val handler = Handler()
        val ok = runCatching {
            val factory = SAXParserFactory.newInstance()
            factory.isNamespaceAware = true
            for (f in listOf(
                "http://xml.org/sax/features/external-general-entities",
                "http://xml.org/sax/features/external-parameter-entities",
                "http://apache.org/xml/features/nonvalidating/load-external-dtd",
            )) runCatching { factory.setFeature(f, false) }
            val reader = factory.newSAXParser().xmlReader
            reader.contentHandler = handler
            reader.errorHandler = handler
            // Whatever the parser supports, an external entity reads as nothing.
            reader.setEntityResolver { _, _ -> InputSource(StringReader("")) }
            reader.parse(InputSource(ByteArrayInputStream(data)))
        }.isSuccess
        // A feed cut off near the end still has its channel and most items;
        // keep what was read as long as the channel itself was.
        if (!handler.sawChannel || (!ok && handler.feed.title.isEmpty())) return null
        val feed = handler.feed
        return feed.copy(
            feedUrl = feedUrl,
            episodes = handler.episodes.toList(),
            linkedNpub = PodcastNostrLink.npub(
                socialInteract = handler.socialNostr,
                personHrefs = handler.personHrefs,
                ownerText = handler.ownerText.toString(),
                description = feed.summary,
            ),
        )
    }

    // ---- Namespaces

    private val namespaces = mapOf(
        "http://www.itunes.com/dtds/podcast-1.0.dtd" to "itunes",
        "https://podcastindex.org/namespace/1.0" to "podcast",
        "http://podcastindex.org/namespace/1.0" to "podcast",
        "https://github.com/Podcastindex-org/podcast-namespace/blob/main/docs/1.0.md" to "podcast",
        "http://purl.org/rss/1.0/modules/content/" to "content",
        "http://www.w3.org/2005/Atom" to "atom",
        "http://search.yahoo.com/mrss/" to "media",
    )

    /** "itunes:image", "podcast:guid", or a bare RSS name like "title". */
    fun key(local: String, uri: String?, qName: String?): String {
        if (!uri.isNullOrEmpty()) {
            val p = namespaces[uri] ?: return "?:$local"
            return "$p:$local"
        }
        // Undeclared prefix: trust what the feed wrote.
        if (qName != null && qName.contains(":")) {
            return if (qName.lowercase().startsWith("itunes:")) "itunes:$local" else qName
        }
        return local
    }

    // ---- Values

    /** `<itunes:duration>`: "3600", "3600.5", "62:03" or "1:02:03". */
    fun seconds(s: String): Int? {
        val t = s.trim()
        if (t.isEmpty()) return null
        val parts = t.split(":")
        if (parts.size > 3) return null
        var total = 0.0
        for (p in parts) {
            val v = p.toDoubleOrNull() ?: return null
            if (v < 0 || v.isNaN() || v.isInfinite()) return null
            total = total * 60 + v
        }
        return total.toInt()
    }

    /** Weekdays are dropped before parsing: feeds get them wrong and java.time would refuse the date. */
    private val dateFormats = listOf(
        "d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss z",
        "d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm z",
    )

    private val formatters: List<DateTimeFormatter> = dateFormats.map {
        DateTimeFormatterBuilder().parseCaseInsensitive().appendPattern(it).toFormatter(Locale.US)
    }

    private val weekday = Regex("^[A-Za-z]{3,9},\\s*")

    /** RFC 822 `<pubDate>`, the common sloppy variants, and ISO 8601. Unix seconds. */
    fun date(s: String): Long? {
        val t = s.trim()
        if (t.isEmpty()) return null
        runCatching { return OffsetDateTime.parse(t).toEpochSecond() }
        val bare = t.replace(weekday, "").replace(Regex("\\s+"), " ")
        for (f in formatters) {
            runCatching { return ZonedDateTime.parse(bare, f).toEpochSecond() }
        }
        return null
    }

    fun yes(s: String?): Boolean {
        val t = s?.trim()?.lowercase() ?: return false
        return t == "yes" || t == "true"
    }

    private fun clean(s: String?): String? = s?.trim()?.takeIf { it.isNotEmpty() }

    // ---- Handler

    private class Handler : DefaultHandler() {
        var feed = PodcastFeed(title = "")
        var sawChannel = false
        val socialNostr = mutableListOf<String>()
        val personHrefs = mutableListOf<String>()
        val ownerText = StringBuilder()
        val episodes = ArrayList<PodcastEpisode>()

        private val stack = ArrayList<String>()
        private val text = StringBuilder()
        private var item: PodcastEpisode? = null
        private var blockId: String? = null
        private var feedSummaryFallback: String? = null
        private var itemSummaryFallback: String? = null

        private val inItem get() = item != null
        private val inChannelValue get() = !inItem && stack.contains("podcast:value")
        private val inOwner get() = stack.contains("itunes:owner")

        override fun startElement(uri: String?, localName: String?, qName: String?, a: Attributes) {
            val local = localName?.takeIf { it.isNotEmpty() } ?: qName?.substringAfter(':') ?: ""
            val k = key(local, uri, qName)
            stack.add(k)
            text.setLength(0)
            fun attr(name: String): String? = a.getValue(name)
            val ep = item
            when (k) {
                "channel" -> sawChannel = true
                "item" -> item = PodcastEpisode(title = "")
                "enclosure" -> if (ep != null && ep.enclosureUrl == null) {
                    item = ep.copy(
                        enclosureUrl = clean(attr("url")),
                        enclosureType = clean(attr("type")),
                        enclosureLength = attr("length")?.trim()?.toLongOrNull()?.takeIf { it > 0 },
                    )
                }
                "itunes:image" ->
                    if (ep != null) item = ep.copy(imageUrl = ep.imageUrl ?: clean(attr("href")))
                    else feed = feed.copy(imageUrl = clean(attr("href")) ?: feed.imageUrl)
                "podcast:chapters" -> if (ep != null) item = ep.copy(chaptersUrl = ep.chaptersUrl ?: clean(attr("url")))
                "podcast:transcript" -> if (ep != null) item = ep.copy(transcriptUrl = ep.transcriptUrl ?: clean(attr("url")))
                "podcast:block" -> blockId = clean(attr("id"))
                "podcast:valueRecipient" -> if (inChannelValue) {
                    val type = clean(attr("type"))
                    val address = clean(attr("address"))
                    if (type != null && address != null) {
                        feed = feed.copy(valueRecipients = feed.valueRecipients + PodcastValueRecipient(
                            name = clean(attr("name")), type = type, address = address,
                            split = attr("split")?.trim()?.toIntOrNull() ?: 0,
                            isFee = yes(attr("fee")),
                        ))
                    }
                }
                "podcast:socialInteract" -> if (!inItem && attr("protocol")?.lowercase() == "nostr") {
                    listOf(attr("accountId"), attr("uri")).mapNotNullTo(socialNostr) { clean(it) }
                }
                "podcast:person" -> if (!inItem) clean(attr("href"))?.let { personHrefs.add(it) }
            }
        }

        override fun characters(ch: CharArray, start: Int, length: Int) {
            text.append(ch, start, length)
        }

        override fun endElement(uri: String?, localName: String?, qName: String?) {
            val k = if (stack.isEmpty()) localName.orEmpty() else stack.removeAt(stack.size - 1)
            val v = text.toString().trim()
            text.setLength(0)
            val parent = stack.lastOrNull()
            if (inOwner && k != "itunes:owner" && v.isNotEmpty()) ownerText.append(' ').append(v)
            val ep = item
            if (ep != null) {
                item = when (k) {
                    "item" -> {
                        val done = if (ep.summary == null) ep.copy(summary = itemSummaryFallback) else ep
                        itemSummaryFallback = null
                        if (done.title.isNotEmpty() || done.enclosureUrl != null) {
                            episodes.add(done)
                        }
                        null
                    }
                    "title" -> if (ep.title.isEmpty()) ep.copy(title = v) else ep
                    "guid" -> ep.copy(guid = v.ifEmpty { null })
                    "link" -> ep.copy(link = clean(v))
                    "description" -> ep.copy(summary = clean(v) ?: ep.summary)
                    "itunes:summary", "content:encoded" -> {
                        itemSummaryFallback = itemSummaryFallback ?: clean(v)
                        ep
                    }
                    "pubDate" -> ep.copy(published = date(v))
                    "itunes:duration" -> ep.copy(duration = seconds(v))
                    "itunes:season", "podcast:season" -> ep.copy(season = ep.season ?: v.toIntOrNull())
                    "itunes:episode", "podcast:episode" -> ep.copy(episodeNumber = ep.episodeNumber ?: v.toIntOrNull())
                    "itunes:block" -> ep.copy(isBlocked = yes(v))
                    else -> ep
                }
                return
            }
            when {
                k == "channel" -> if (feed.summary == null) feed = feed.copy(summary = feedSummaryFallback)
                k == "title" && parent == "channel" -> feed = feed.copy(title = v)
                k == "link" && parent == "channel" -> feed = feed.copy(link = clean(v))
                k == "url" && parent == "image" -> feed = feed.copy(imageUrl = feed.imageUrl ?: clean(v))
                k == "description" && parent == "channel" -> feed = feed.copy(summary = clean(v))
                k == "itunes:summary" && parent == "channel" -> feedSummaryFallback = clean(v)
                k == "itunes:author" && parent == "channel" -> feed = feed.copy(author = clean(v))
                k == "language" && parent == "channel" -> feed = feed.copy(language = clean(v))
                k == "podcast:guid" -> feed = feed.copy(declaredGuid = clean(v))
                k == "podcast:medium" -> feed = feed.copy(medium = clean(v)?.lowercase())
                k == "podcast:license" -> feed = feed.copy(license = clean(v))
                k == "itunes:block" && parent == "channel" -> if (yes(v)) feed = feed.copy(isBlocked = true)
                k == "podcast:block" -> {
                    // Only an unbounded block names us; a slugged one names another service.
                    if (blockId == null && yes(v)) feed = feed.copy(isBlocked = true)
                    blockId = null
                }
            }
        }
    }
}
