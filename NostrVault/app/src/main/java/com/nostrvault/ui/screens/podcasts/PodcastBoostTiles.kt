package com.nostrvault.ui.screens.podcasts

import com.nostrvault.data.podcast.DiscoveredNostrShow
import com.nostrvault.data.podcast.NostrPodcastEpisode
import com.nostrvault.data.podcast.PodcastBoostRow
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastFeed
import com.nostrvault.data.podcast.PodcastId
import com.nostrvault.data.podcast.PodcastShowRef

/**
 * One "Boosted by people you follow" tile: something to draw and open.
 * [episode] set: opens the episode page. [show] set: opens the show page (and
 * its feed is fetched as the tile appears, so the item can be found in it).
 * Neither: a text tile with the booster's words; [link] opens in the browser
 * only when tapped.
 */
data class PodcastBoostTile(
    val row: PodcastBoostRow,
    val title: String,
    val art: String? = null,
    val show: PodcastShowRef? = null,
    val episode: PodcastEpisodeRef? = null,
    val link: String? = null,
) {
    val key: String get() = row.key
    val isText: Boolean get() = show == null && episode == null
}

/**
 * Turns a boosted row's GUIDs into a tile (NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md §4b.5).
 * Neither the receipt nor the note carries a title or cover, so this resolves
 * locally, with no directory:
 * - a Nostr episode discovery holds (NIP-F4 54 / podstr 30054) whose `i` names the same item GUID;
 * - a feed the page already knows (your shows, feeds people share) whose
 *   `<podcast:guid>` is the boosted show, or whose URL gives that GUID
 *   ([PodcastId.feedGuid]: UUIDv5 of the URL). Once loaded, the item is looked up in it.
 * The rest stay text tiles. Podcast Index has no keyless GUID -> feed URL
 * lookup, so it isn't used. Web twin: podcast-boost-tiles.js.
 */
object PodcastBoostTiles {
    /** show GUID -> feed URL, for the feeds the page knows; a loaded feed's declared GUID wins. */
    fun feedsByGuid(urls: Collection<String>, feed: (String) -> PodcastFeed?): Map<String, String> {
        val out = HashMap<String, String>()
        for (url in urls) {
            runCatching { PodcastId.feedGuid(url) }.getOrNull()?.let { out.putIfAbsent(it, url) }
            feed(url)?.declaredGuid?.takeIf { it.isNotEmpty() }?.let { out[it] = url }
        }
        return out
    }

    /** item GUID -> (episode, show) for the Nostr episodes discovery holds. */
    fun nostrEpisodesByGuid(shows: List<DiscoveredNostrShow>): Map<String, Pair<NostrPodcastEpisode, DiscoveredNostrShow>> {
        val out = HashMap<String, Pair<NostrPodcastEpisode, DiscoveredNostrShow>>()
        for (show in shows) for (ep in show.episodes) for (id in ep.podcastIds) {
            if (id is PodcastId.Episode) out.putIfAbsent(id.guid, ep to show)
        }
        return out
    }

    fun tile(
        row: PodcastBoostRow,
        feeds: Map<String, String>,
        nostrEpisodes: Map<String, Pair<NostrPodcastEpisode, DiscoveredNostrShow>>,
        feed: (String) -> PodcastFeed?,
        failed: (String) -> Boolean = { false },
    ): PodcastBoostTile {
        val guid = row.podcastId.guid
        val isEpisode = row.podcastId is PodcastId.Episode
        if (isEpisode) nostrEpisodes[guid]?.let { (ep, show) ->
            PodcastEpisodeRef.of(ep, show)?.let { return PodcastBoostTile(row, it.title, it.artworkUrl, it.show, it) }
        }
        val showGuid = if (isEpisode) row.showId?.guid else guid
        val url = showGuid?.let { feeds[it] }
        if (url != null) {
            val parsed = feed(url)
            val item = if (parsed != null && isEpisode) parsed.episodes.firstOrNull { it.guid == guid } else null
            val ref = item?.let { PodcastEpisodeRef.of(it, parsed!!, url) }
            if (ref != null) return PodcastBoostTile(row, ref.title, ref.artworkUrl, ref.show, ref)
            if (!failed(url)) return PodcastBoostTile(
                row,
                title = parsed?.title?.takeIf { it.isNotBlank() } ?: PodcastsPageFilter.host(url) ?: url,
                art = parsed?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                show = PodcastShowRef.Feed(url),
            )
        }
        val words = row.messages.firstOrNull()?.text
        val title = when {
            words.isNullOrEmpty() -> "${kindWord(row.hint)} on ${PodcastsPageFilter.host(row.hint) ?: "Nostr"}"
            words.length > 80 -> words.take(79) + "…"
            else -> words
        }
        return PodcastBoostTile(row, title, link = row.hint?.let(PodcastDiscoveryIndex::httpUrl))
    }

    /** "Song" for a Fountain track link, else "Episode". */
    private fun kindWord(hint: String?): String =
        if (hint != null && Regex("/(track|album)/").containsMatchIn(hint)) "Song" else "Episode"
}
