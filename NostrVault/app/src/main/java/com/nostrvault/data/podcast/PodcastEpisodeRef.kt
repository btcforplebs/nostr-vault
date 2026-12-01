package com.nostrvault.data.podcast

/**
 * A show the Podcasts tab can open: an RSS feed, or a NIP-F4 / podstr show by
 * the key that signs its episodes. Apple twin: PodcastShowRef.
 */
sealed class PodcastShowRef {
    data class Feed(val url: String) : PodcastShowRef()
    data class Nostr(val pubkey: String) : PodcastShowRef()

    val subscription: PodcastSubscription
        get() = when (this) {
            is Feed -> PodcastSubscription.Feed(url)
            is Nostr -> PodcastSubscription.Show(pubkey)
        }

    companion object {
        fun of(subscription: PodcastSubscription): PodcastShowRef = when (subscription) {
            is PodcastSubscription.Feed -> Feed(subscription.url)
            is PodcastSubscription.Show -> Nostr(subscription.pubkey)
        }
    }
}

/**
 * One episode as the tab shows and plays it, from an RSS item or a Nostr
 * episode event, so both kinds share the episode page and the player.
 * Apple twin: PodcastEpisodeRef.swift.
 */
data class PodcastEpisodeRef(
    /**
     * Stable across launches: the item guid when there is one, so the
     * remembered place (AudioResumeStore) and the player's Episode source
     * follow the episode, and an RSS episode and its Nostr twin share one place.
     */
    val playKey: String,
    val title: String,
    val showTitle: String,
    val show: PodcastShowRef,
    val audioUrl: String,
    val artworkUrl: String? = null,
    val duration: Int? = null,
    /** Unix seconds. */
    val published: Long? = null,
    val summary: String? = null,
    /** The episode's web page, opened from the episode page. */
    val link: String? = null,
    val podcastId: PodcastId? = null,
) {
    val id: String get() = playKey
    /** The player's id for this episode. */
    val playerId: String get() = "podcast:$playKey"

    companion object {
        fun of(episode: PodcastEpisode, feed: PodcastFeed, feedUrl: String): PodcastEpisodeRef? {
            if (episode.isBlocked) return null
            val audio = episode.audioUrl ?: return null
            val guid = episode.guid?.takeIf { it.isNotEmpty() }
            return PodcastEpisodeRef(
                playKey = guid ?: audio,
                title = episode.title.ifEmpty { "Untitled episode" },
                showTitle = feed.title,
                show = PodcastShowRef.Feed(feedUrl),
                audioUrl = audio,
                artworkUrl = (episode.imageUrl ?: feed.imageUrl)?.let(PodcastDiscoveryIndex::httpUrl),
                duration = episode.duration,
                published = episode.published,
                summary = episode.summary?.let(PodcastText::plain),
                link = episode.link,
                podcastId = episode.podcastId,
            )
        }

        fun of(episode: NostrPodcastEpisode, show: DiscoveredNostrShow): PodcastEpisodeRef? {
            val audio = PodcastDiscoveryIndex.httpUrl(episode.audioUrl) ?: return null
            val guid = episode.podcastIds.firstOrNull { it is PodcastId.Episode }
            return PodcastEpisodeRef(
                playKey = guid?.guid ?: ("nostr:" + episode.eventId),
                title = episode.title.ifEmpty { "Untitled episode" },
                showTitle = show.title ?: "Podcast",
                show = PodcastShowRef.Nostr(show.pubkey),
                audioUrl = audio,
                artworkUrl = (episode.imageUrl ?: show.imageUrl)?.let(PodcastDiscoveryIndex::httpUrl),
                duration = episode.duration,
                published = episode.published,
                summary = episode.summary?.let(PodcastText::plain),
                link = null,
                podcastId = guid,
            )
        }
    }
}

/** Show notes arrive as HTML; the tab shows them as plain text. */
object PodcastText {
    private val tag = Regex("<[^>]+>")
    private val breaks = Regex("<\\s*(br|/p|/div|/li|/h[1-6])\\s*/?\\s*>", RegexOption.IGNORE_CASE)
    private val blankRuns = Regex("\\n{3,}")

    fun plain(html: String): String {
        var s = breaks.replace(html, "\n")
        s = tag.replace(s, "")
        // In order: &amp; last, so "&amp;lt;" reads as "&lt;", not "<".
        val entities = listOf("&nbsp;" to " ", "&quot;" to "\"", "&#39;" to "'", "&apos;" to "'", "&lt;" to "<", "&gt;" to ">", "&amp;" to "&")
        for ((k, v) in entities) s = s.replace(k, v)
        s = blankRuns.replace(s, "\n\n")
        return s.trim()
    }
}
