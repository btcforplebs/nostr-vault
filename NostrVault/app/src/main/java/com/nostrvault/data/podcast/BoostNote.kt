package com.nostrvault.data.podcast

import com.nostrvault.util.findAllOnce
import java.net.URI

/**
 * A note that says "I boosted this episode / track". Podcasting 2.0 apps
 * (OnlyBoosts, Boost Me Bitch, Fountain, MSP 2.0 …) all write the same
 * NIP-73 tags and each its own text, so the tags decide
 * (`RESEARCH/PC20_ONLYBOOSTS_BOOSTMEBITCH.md` §3, ChadFarrow/PC20-Nostr
 * `pc20-boost-notes.md`):
 *
 * ```
 * ["i","podcast:guid:<show>", <hint>]       the show, first
 * ["i","podcast:item:guid:<item>", <hint>]  the boosted item, right after
 *                                           (Fountain writes it right before)
 * ["t","boostagram"] / ["amount", msat] / ["q", <9735>] / nostr:nevent1…
 * ```
 *
 * Older OnlyBoosts notes without tags still count by their text
 * ("⚡Just boosted …", a 🎙 line, a 🎵 line, the episode page).
 *
 * The note row shows a Play row for it ([com.nostrvault.ui.screens.podcasts.BoostPlayCard]).
 * Apple twin: BoostNote.swift.
 */
data class BoostNote(
    /** The show's feed GUID: the note's first `podcast:guid` tag. */
    val showGuid: String?,
    /** The boosted episode / track: the `podcast:item:guid` paired with the first show. */
    val itemGuid: String?,
    /**
     * The web page the note links for the episode: its `r` tag, else an `i`
     * tag's hint, else the last link in the text. Null is fine when the note
     * has a show GUID: the show is then looked up by GUID.
     */
    val pageUrl: String?,
    /** The 🎵 line ("Sense Of Awe - Haleen"), else null. */
    val trackLine: String?,
    /** The 🎙 line ("Show • Episode"), else null. */
    val showLine: String?,
    /** What the "<who> boosted N sats to <what>" sentence names, minus its "from …" / "via …" tail. */
    val sentenceTarget: String?,
) {
    /** What the Play row names: the 🎵 line, else the 🎙 line's episode, else the sentence's target. */
    val label: String? get() = trackLine ?: episodeTitle ?: sentenceTarget ?: showLine

    /** The episode title in the 🎙 line, after its " • ". */
    val episodeTitle: String?
        get() {
            val line = showLine ?: return null
            val at = line.indexOf(" • ")
            if (at < 0) return null
            return line.substring(at + 3).trim().ifEmpty { null }
        }

    /** The show title in the 🎙 line, before its " • ". */
    val showTitle: String?
        get() = showLine?.split(" • ")?.firstOrNull()?.trim()?.ifEmpty { null }

    /** Whether the note names only a show (an album, say): Play then starts its first item. */
    val showOnly: Boolean get() = itemGuid == null && trackLine == null && showLine == null && showGuid != null

    /** The boost this link belongs to, when [url] is its page. */
    fun owns(url: String): Boolean {
        val page = pageUrl ?: return false
        return sameLink(url, page)
    }

    /** Whether [episode] is the boosted item: by GUID when the note has one, else by the 🎵 / 🎙 title. */
    fun matches(episode: PodcastEpisode): Boolean {
        itemGuid?.let { return episode.guid == it }
        if (showOnly) return false
        val title = episode.title.trim()
        if (title.isEmpty()) return false
        if (episodeTitle?.equals(title, ignoreCase = true) == true) return true
        trackLine?.let { track ->
            if (track.equals(title, ignoreCase = true)) return true
            if (track.lowercase().startsWith(title.lowercase() + " - ")) return true
        }
        return false
    }

    /** The boosted item among a show's: the matching one, or for a note that names only the show, its first. */
    fun item(episodes: List<PodcastEpisode>): PodcastEpisode? =
        if (showOnly) episodes.firstOrNull() else episodes.firstOrNull(::matches)

    /**
     * Whether [feed] is the boosted show. With a show GUID it must be the
     * feed's own (declared, or the UUIDv5 of its URL), so a page can't send
     * the Play row to some other feed. Without one, any feed the page names.
     */
    fun isShow(feed: PodcastFeed): Boolean {
        val guid = showGuid ?: return true
        return feed.guid?.lowercase() == guid.lowercase()
    }

    companion object {
        /** `t` values that mark a boost. */
        val BOOST_TOPICS = setOf("boost", "boostagram", "value4value")

        private val SATS = Regex("\\b[0-9][0-9,]* ?sats?\\b")
        private val IMAGE_ENDINGS = listOf(".png", ".jpg", ".jpeg", ".gif", ".webp", ".avif")

        /**
         * A boost note, or null. With a `podcast:guid` / `podcast:item:guid`
         * tag, a note counts when it also shows payment (OnlyBoosts'
         * `classify.py` rule): a `t` boost / boostagram / value4value, an
         * `amount`, a quoted receipt (`q`, `nostr:nevent1…`), or "boosted" /
         * "sats" in the text. Without one, the old OnlyBoosts text: "boosted"
         * beside a 🎙/🎵 line, and a page to find it from.
         */
        fun parse(tags: List<List<String>>, content: String): BoostNote? {
            val ids = mutableListOf<Pair<PodcastId, String?>>()
            var rTag: String? = null
            var paid = false
            for (tag in tags) {
                if (tag.size < 2) continue
                when (tag[0]) {
                    "t" -> if (tag[1].lowercase() in BOOST_TOPICS) paid = true
                    "amount" -> if ((tag[1].toLongOrNull() ?: 0) > 0) paid = true
                    "q" -> if (tag[1].isNotEmpty()) paid = true
                    "r" -> if (rTag == null) rTag = tag[1]
                    "i" -> {
                        val id = PodcastId.fromValue(tag[1]) ?: continue
                        if (id is PodcastId.Publisher) continue
                        ids.add(id to tag.getOrNull(2)?.takeIf { it.isNotEmpty() })
                    }
                }
            }
            val (show, item) = boosted(ids)

            var trackLine: String? = null
            var showLine: String? = null
            var sentence: String? = null
            var lastLink: String? = null
            for (raw in content.split("\r\n", "\n", "\r")) {
                val line = raw.trim()
                if (trackLine == null) after("🎵", line)?.let { trackLine = it }
                if (showLine == null) after("🎙", line)?.let { showLine = it }
                if (sentence == null) sentence = sentenceTarget(line)
                if (line.startsWith("https://") && !line.contains(" ") && !isImage(line)) lastLink = line
            }
            val lower = content.lowercase()
            val saysBoost = lower.contains("boosted")
            if (!paid) {
                paid = saysBoost || lower.contains("nostr:nevent1") || lower.contains("nostr:note1") ||
                    SATS.containsMatchIn(lower)
            }
            val hints = listOfNotNull(item?.second, show?.second)
            val page = (listOfNotNull(rTag) + hints + listOfNotNull(lastLink)).firstNotNullOfOrNull(::httpsUrl)

            if (show != null || item != null) {
                if (!paid) return null
                // Something to find the show by.
                if (show == null && page == null) return null
            } else {
                // No tags: the old OnlyBoosts text.
                if (!saysBoost || (trackLine == null && showLine == null) || page == null) return null
            }
            return BoostNote(
                showGuid = show?.first,
                itemGuid = item?.first,
                pageUrl = page,
                trackLine = trackLine,
                showLine = showLine,
                sentenceTarget = sentence,
            )
        }

        /** [parse] for a note row, skipping the work for the many notes that can't be boosts. */
        fun find(tags: List<List<String>>, content: String): BoostNote? {
            val tagged = tags.any { it.size >= 2 && it[0] == "i" && it[1].startsWith("podcast:") }
            if (!tagged && !content.contains("boosted", ignoreCase = true)) return null
            return parse(tags, content)
        }

        /**
         * The boosted show and item from the note's `i` tags, in order: the
         * first show, and the item right after it (the spec's order) or right
         * before it (Fountain's). Later pairs are left out. A note with items
         * and no show keeps its first item.
         */
        fun boosted(ids: List<Pair<PodcastId, String?>>): Pair<Pair<String, String?>?, Pair<String, String?>?> {
            fun itemAt(i: Int): Pair<String, String?>? {
                val (id, hint) = ids.getOrNull(i) ?: return null
                return if (id is PodcastId.Episode) id.guid to hint else null
            }
            val first = ids.indexOfFirst { it.first is PodcastId.Show }
            if (first < 0) return null to itemAt(0)
            val show = ids[first].first.guid to ids[first].second
            return show to (itemAt(first + 1) ?: itemAt(first - 1))
        }

        /**
         * "rev.hodl boosted 121 sats to Sing For You by The Doerfels from ITDV
         * music playlist via BoostMeBitch" → "Sing For You by The Doerfels";
         * "Reed boosted 100 sats → Various & Assorted" → "Various & Assorted".
         */
        fun sentenceTarget(line: String): String? {
            val boosted = line.indexOf(" boosted ", ignoreCase = true)
            if (boosted < 0) return null
            val rest = line.substring(boosted + " boosted ".length)
            var target: String = run {
                for (marker in listOf(" sats to ", " sat to ")) {
                    val at = rest.indexOf(marker, ignoreCase = true)
                    if (at >= 0) return@run rest.substring(at + marker.length)
                }
                val arrow = rest.indexOf("→")
                if (arrow >= 0) return@run rest.substring(arrow + 1)
                return null
            }
            for (tail in listOf(" via ", " from ")) {
                val at = target.lastIndexOf(tail, ignoreCase = true)
                if (at >= 0) target = target.substring(0, at)
            }
            return target.trim().ifEmpty { null }
        }

        /** The rest of [line] after a leading [emoji] (and its variation selector), trimmed; null when it doesn't start with it. */
        fun after(emoji: String, line: String): String? {
            if (!line.startsWith(emoji)) return null
            var i = emoji.length
            while (i < line.length) {
                val cp = line.codePointAt(i)
                val selector = cp in 0xFE00..0xFE0F || cp in 0xE0100..0xE01EF
                if (!selector && !Character.isWhitespace(cp)) break
                i += Character.charCount(cp)
            }
            return line.substring(i).trim().ifEmpty { null }
        }

        fun httpsUrl(s: String): String? {
            val t = s.trim()
            val uri = runCatching { URI(t) }.getOrNull() ?: return null
            if (uri.scheme?.lowercase() != "https" || uri.host.isNullOrEmpty()) return null
            return t
        }

        fun isImage(s: String): Boolean {
            val path = (runCatching { URI(s).path }.getOrNull() ?: s).lowercase()
            return IMAGE_ENDINGS.any { path.endsWith(it) }
        }

        /** Two links to the same page, ignoring a trailing slash and the host's case. */
        fun sameLink(a: String, b: String): Boolean {
            fun key(u: String): String? {
                val uri = runCatching { URI(u.trim()) }.getOrNull() ?: return null
                var s = (uri.host?.lowercase() ?: "") + (uri.rawPath ?: "")
                s = s.trimEnd('/')
                return s + "?" + (uri.rawQuery ?: "")
            }
            val ka = key(a) ?: return false
            return ka == key(b)
        }
    }
}

/**
 * Whether this feed's GUID is bound to [url]: it declares none (so its GUID
 * is the UUIDv5 of the URL), or the one it declares is that UUIDv5.
 * Otherwise the declared GUID is only the feed's own claim.
 */
fun PodcastFeed.guidIsBound(url: String): Boolean {
    val declared = declaredGuid?.trim()
    if (declared.isNullOrEmpty()) return true
    return declared.lowercase() == PodcastId.feedGuid(url)
}

/** The feed a boost note's web page names. Apple twin: BoostPageFeedLink. */
object BoostPageFeedLink {
    /** Bytes of the page searched for its `<link rel="alternate">`: it sits in `<head>`. */
    const val MAX_PAGE_BYTES = 64 * 1024

    private val LINK_TAG = Regex("<link\\b[^>]*>", RegexOption.IGNORE_CASE)
    private val META_TAG = Regex("<meta\\b[^>]*>", RegexOption.IGNORE_CASE)

    /**
     * The first RSS / Atom feed a page names with
     * `<link rel="alternate" type="application/rss+xml" href="…">`,
     * resolved against [page]. Only https.
     */
    fun feedUrl(html: String, page: String): String? {
        for (m in LINK_TAG.findAllOnce(html)) {
            val tag = m.value
            val rel = attribute("rel", tag)?.lowercase() ?: continue
            if ("alternate" !in rel.split(" ")) continue
            val type = attribute("type", tag)?.lowercase() ?: continue
            if (!(type.contains("rss") || type.contains("atom") || type == "application/xml")) continue
            val href = attribute("href", tag)?.trim()?.takeIf { it.isNotEmpty() } ?: continue
            resolveHttps(decodeEntities(href), page)?.let { return it }
        }
        return null
    }

    /** The page's `og:image` (or `twitter:image`), https only. */
    fun imageUrl(html: String, page: String): String? {
        for (m in META_TAG.findAllOnce(html)) {
            val tag = m.value
            val key = (attribute("property", tag) ?: attribute("name", tag))?.lowercase()
            if (key != "og:image" && key != "twitter:image") continue
            val content = attribute("content", tag)?.trim() ?: continue
            resolveHttps(decodeEntities(content), page)?.let { return it }
        }
        return null
    }

    /** An attribute's value in one tag, quoted with " or '. */
    fun attribute(name: String, tag: String): String? {
        val re = Regex("\\b$name\\s*=\\s*(\"([^\"]*)\"|'([^']*)')", RegexOption.IGNORE_CASE)
        val m = re.find(tag) ?: return null
        return m.groups[2]?.value ?: m.groups[3]?.value
    }

    private fun resolveHttps(href: String, page: String): String? {
        val url = runCatching { URI(page).resolve(URI(href)) }.getOrNull() ?: return null
        if (url.scheme?.lowercase() != "https" || url.host.isNullOrEmpty()) return null
        return url.toString()
    }

    private fun decodeEntities(s: String) = s.replace("&amp;", "&")
}
