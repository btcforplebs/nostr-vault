package com.nostrvault.data.podcast

import java.net.URI

/**
 * One show, read on the device from the show's own RSS feed (B4 of the
 * Audio plan, RESEARCH/NV_PODCASTS_RSS_DESIGN_2026_11_20.md §11). No
 * directory and no proxy: the app fetches the one feed the user opens and
 * [PodcastFeedParser] turns it into this. Apple twin: PodcastFeed.swift.
 */
data class PodcastFeed(
    /** Where the feed was fetched from, when known. */
    val feedUrl: String? = null,
    val title: String,
    val author: String? = null,
    val summary: String? = null,
    /** The show's web page (`<link>`). */
    val link: String? = null,
    val imageUrl: String? = null,
    val language: String? = null,
    /** `<podcast:medium>`: "podcast", "music", "audiobook" and so on. */
    val medium: String? = null,
    /** `<podcast:license>`, shown where a feed has one. */
    val license: String? = null,
    /** The feed's own `<podcast:guid>`, when it carries one. */
    val declaredGuid: String? = null,
    /**
     * `<itunes:block>yes` or an unbounded `<podcast:block>yes`: the publisher
     * asked apps not to list the show. A slugged `<podcast:block id=…>` names
     * another service and never applies to us.
     */
    val isBlocked: Boolean = false,
    /** `<podcast:value>` recipients, only to display who gets paid (no keysend, Logen 2026-11-20 call 3). */
    val valueRecipients: List<PodcastValueRecipient> = emptyList(),
    /** An npub the feed itself names (see [PodcastNostrLink]). A claim by the feed, never verified. */
    val linkedNpub: String? = null,
    val episodes: List<PodcastEpisode> = emptyList(),
) {
    /** The declared GUID, else the namespace's UUIDv5 of the feed URL. Null when neither is known. */
    val guid: String?
        get() {
            if (!declaredGuid.isNullOrEmpty()) return declaredGuid
            if (feedUrl.isNullOrEmpty()) return null
            return PodcastId.feedGuid(feedUrl)
        }

    /** The show's NIP-73 ID, when it has a GUID. */
    val id: PodcastId? get() = guid?.let { PodcastId.Show(it) }

    /** Episodes a listener can open: with an http(s) enclosure, not blocked one by one. Newest first. */
    val playableEpisodes: List<PodcastEpisode>
        get() = episodes
            .filter { !it.isBlocked && it.audioUrl != null }
            .sortedByDescending { it.published ?: Long.MIN_VALUE }
}

/** One `<item>` of a feed. */
data class PodcastEpisode(
    val title: String,
    /** The item's `<guid>`: the NIP-73 episode GUID. Opaque, compared exactly. */
    val guid: String? = null,
    val enclosureUrl: String? = null,
    val enclosureType: String? = null,
    /** Bytes, from `<enclosure length>`. Feeds often send 0; that means unknown (null). */
    val enclosureLength: Long? = null,
    /** Unix seconds, from `<pubDate>`. */
    val published: Long? = null,
    /** Seconds, from `<itunes:duration>`. */
    val duration: Int? = null,
    val summary: String? = null,
    val link: String? = null,
    val imageUrl: String? = null,
    val season: Int? = null,
    val episodeNumber: Int? = null,
    val chaptersUrl: String? = null,
    val transcriptUrl: String? = null,
    /** `<itunes:block>yes` on the item. */
    val isBlocked: Boolean = false,
) {
    /** The episode's NIP-73 ID. No `<guid>`: it can play but has nothing to comment on. */
    val podcastId: PodcastId? get() = guid?.takeIf { it.isNotEmpty() }?.let { PodcastId.Episode(it) }

    /** The enclosure URL when it is http(s). */
    val audioUrl: String?
        get() {
            val s = enclosureUrl ?: return null
            val scheme = runCatching { URI(s).scheme }.getOrNull()?.lowercase() ?: return null
            return if (scheme == "https" || scheme == "http") s else null
        }

    val id: String get() = guid ?: enclosureUrl ?: title
}

/** One `<podcast:valueRecipient>`. */
data class PodcastValueRecipient(
    val name: String? = null,
    /** "node" (keysend pubkey) or "lnaddress". */
    val type: String,
    val address: String,
    val split: Int,
    /** `fee="true"`: comes off the top before the splits. */
    val isFee: Boolean = false,
)
