package com.nostrvault.ui.screens.podcasts

import com.nostrvault.data.podcast.DiscoveredNostrShow
import com.nostrvault.data.podcast.DiscoveredPodcastFeed
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastDiscoveryPeople
import com.nostrvault.data.podcast.PodcastDiscoveryResult
import com.nostrvault.data.podcast.PodcastDiscoveryRing
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastFeed
import com.nostrvault.data.podcast.PodcastMention
import com.nostrvault.data.podcast.PodcastSubscription
import java.net.URI

/** The top-right menu's Show choice: which sections the page lists. Apple/web twins: PodcastsShow. */
enum class PodcastsShow(val title: String) {
    ALL("All"),
    MINE("My shows"),
    FOLLOWS("Follows"),
    HOP2("Hop 2"),
}

/** The top-right menu's Sort choice. Apple/web twins: PodcastsSort. */
enum class PodcastsSort(val title: String) {
    /** Today's order: your web first, then more people, then newest ([com.nostrvault.data.podcast.PodcastDiscoveryIndex.ranked]). */
    MOST_SHARED("Most shared"),
    /** Newest share first (`people.latest`); needs no fetch. */
    RECENTLY_SHARED("Recently shared"),
    /** Newest episode first, for rows whose episodes are known; rows not loaded yet keep Most shared order below them. */
    NEWEST_EPISODE("Newest episode"),
}

/** One of your subscriptions, as the page knows it right now (feed or Nostr show loaded or not). */
data class PodcastsMyShow(
    val item: PodcastSubscription,
    val title: String,
    val author: String? = null,
    val art: String? = null,
    val isNostr: Boolean = false,
    /** Playable episodes, empty until the feed or show is loaded. */
    val episodes: List<PodcastEpisodeRef> = emptyList(),
) {
    val key: String get() = item.key
    val newest: Long? get() = episodes.mapNotNull { it.published }.maxOrNull()

    companion object {
        /**
         * Your subscriptions as the page draws them, from what is loaded now:
         * a feed's parsed copy, or a Nostr show from discovery (when it has
         * episodes there) or from its own fetch.
         */
        fun of(
            items: List<PodcastSubscription>,
            feed: (String) -> PodcastFeed?,
            nostr: (String) -> DiscoveredNostrShow?,
        ): List<PodcastsMyShow> = items.map { item ->
            when (item) {
                is PodcastSubscription.Feed -> {
                    val parsed = feed(item.url)
                    val host = PodcastsPageFilter.host(item.url) ?: item.url
                    PodcastsMyShow(
                        item = item,
                        title = parsed?.title?.takeIf { it.isNotBlank() } ?: host,
                        author = parsed?.author,
                        art = parsed?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                        episodes = parsed?.let { f -> f.playableEpisodes.mapNotNull { PodcastEpisodeRef.of(it, f, item.url) } }.orEmpty(),
                    )
                }
                is PodcastSubscription.Show -> {
                    val show = nostr(item.pubkey)
                    PodcastsMyShow(
                        item = item,
                        title = show?.title ?: "Podcast on Nostr",
                        art = show?.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
                        isNostr = true,
                        episodes = show?.let { s -> s.episodes.mapNotNull { PodcastEpisodeRef.of(it, s) } }.orEmpty(),
                    )
                }
            }
        }
    }
}

/** A discovered show row: a Nostr show, or an RSS feed with its parsed copy once fetched. */
sealed class PodcastsFound {
    abstract val key: String
    abstract val people: PodcastDiscoveryPeople

    data class Nostr(val show: DiscoveredNostrShow) : PodcastsFound() {
        override val key: String get() = "nostr:${show.pubkey}"
        override val people: PodcastDiscoveryPeople get() = show.people
    }

    data class Feed(val feed: DiscoveredPodcastFeed, val parsed: PodcastFeed?) : PodcastsFound() {
        override val key: String get() = "feed:${feed.url}"
        override val people: PodcastDiscoveryPeople get() = feed.people
    }

    /** Newest episode date, or null while the feed isn't loaded. */
    val newest: Long?
        get() = when (this) {
            is Nostr -> show.episodes.maxOfOrNull { it.published }
            is Feed -> parsed?.playableEpisodes?.mapNotNull { it.published }?.maxOrNull()
        }
}

/** A capped section: the rows to draw and how many there are in all (for "Show all"). */
data class PodcastsPart<T>(val rows: List<T>, val total: Int) {
    val hasMore: Boolean get() = total > rows.size
}

/** Everything the Podcasts page draws, after search, Show and Sort. Empty parts are hidden. */
data class PodcastsPageContent(
    val myShows: List<PodcastsMyShow>,
    val showMine: Boolean,
    val newEpisodes: PodcastsPart<PodcastEpisodeRef>,
    val follows: PodcastsPart<PodcastsFound>,
    val hop2: PodcastsPart<PodcastsFound>,
    val mentions: PodcastsPart<PodcastMention>,
) {
    /** True when nothing at all matched (search or Show left every part empty). */
    val isEmpty: Boolean
        get() = myShows.isEmpty() && newEpisodes.total == 0 && follows.total == 0 && hop2.total == 0 && mentions.total == 0
}

/**
 * The Podcasts page's search, Show filter, Sort and section caps, as one pure
 * function so its tests pin the same cases on every platform. Search only
 * looks at what the app already has (no directory, no proxy: Logen 2026-11-25).
 * Apple twin: PodcastsPageFilter.swift; web: podcasts-page-filter.js.
 */
object PodcastsPageFilter {
    const val NEW_EPISODES_CAP = 5
    const val FOLLOWS_CAP = 8
    const val HOP2_CAP = 5
    const val MENTIONED_CAP = 3

    /** Every word of the query is in one of the fields, ignoring case. A blank query matches everything. */
    fun matches(query: String, fields: List<String?>): Boolean {
        val words = query.trim().lowercase().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return true
        val text = fields.filterNotNull().joinToString(" ").lowercase()
        return words.all { it in text }
    }

    fun host(url: String?): String? = url?.let { runCatching { URI(it.trim()).host }.getOrNull() }?.removePrefix("www.")

    /** What search reads for a discovered row: title, author, host names, the feed's site. */
    fun fields(row: PodcastsFound, names: (String) -> String?): List<String?> = when (row) {
        is PodcastsFound.Nostr -> listOf(row.show.title, host(row.show.website)) + row.show.hosts.map(names) + listOfNotNull(names(row.show.pubkey))
        is PodcastsFound.Feed -> listOf(row.parsed?.title, row.parsed?.author, host(row.feed.url))
    }

    fun build(
        mine: List<PodcastsMyShow>,
        found: PodcastDiscoveryResult,
        feeds: (String) -> PodcastFeed?,
        query: String,
        show: PodcastsShow,
        sort: PodcastsSort,
        expanded: Set<String> = emptySet(),
        names: (String) -> String? = { null },
    ): PodcastsPageContent {
        val showMine = show == PodcastsShow.ALL || show == PodcastsShow.MINE
        val showFollows = show == PodcastsShow.ALL || show == PodcastsShow.FOLLOWS
        val showHop2 = show == PodcastsShow.ALL || show == PodcastsShow.HOP2

        // My shows and their new episodes.
        val myAll = mine.filter { matches(query, listOf(it.title, it.author)) }
        val myRows = if (sort == PodcastsSort.NEWEST_EPISODE) newestFirst(myAll) { it.newest } else myAll
        val myEpisodes = if (showMine) episodes(mine, query) else emptyList()

        // Discovered rows: Nostr shows then RSS feeds, each already ranked; feeds a publisher blocked are left out.
        val rows = found.shows.map { PodcastsFound.Nostr(it) } +
            found.feeds.map { PodcastsFound.Feed(it, feeds(it.url)) }.filter { it.parsed?.isBlocked != true }
        val matching = rows.filter { matches(query, fields(it, names)) }
        val ranked = PodcastsFoundSort.sorted(matching, sort)
        val web = ranked.filter { it.people.ring == PodcastDiscoveryRing.WEB }
        val circle = ranked.filter { it.people.ring == PodcastDiscoveryRing.CIRCLE }

        // Mentions follow the Show choice by ring; they have no episodes to sort by.
        val mentions = found.mentions
            .filter { m ->
                when (show) {
                    PodcastsShow.ALL -> true
                    PodcastsShow.MINE -> false
                    PodcastsShow.FOLLOWS -> m.people.ring == PodcastDiscoveryRing.WEB
                    PodcastsShow.HOP2 -> m.people.ring == PodcastDiscoveryRing.CIRCLE
                }
            }
            .filter { matches(query, listOf(host(it.hint), it.hint)) }
            .let { if (sort == PodcastsSort.RECENTLY_SHARED) it.sortedByDescending { m -> m.people.latest } else it }

        return PodcastsPageContent(
            myShows = if (showMine) myRows else emptyList(),
            showMine = showMine,
            newEpisodes = cap(myEpisodes, NEW_EPISODES_CAP, Section.NEW_EPISODES in expanded),
            follows = cap(if (showFollows) web else emptyList(), FOLLOWS_CAP, Section.FOLLOWS in expanded),
            hop2 = cap(if (showHop2) circle else emptyList(), HOP2_CAP, Section.HOP2 in expanded),
            mentions = cap(mentions, MENTIONED_CAP, Section.MENTIONED in expanded),
        )
    }

    /** Latest episodes across your shows, newest first, each once; matched on episode or show title. */
    fun episodes(mine: List<PodcastsMyShow>, query: String): List<PodcastEpisodeRef> =
        mine.flatMap { it.episodes }
            .distinctBy { it.playKey }
            .filter { matches(query, listOf(it.title, it.showTitle)) }
            .sortedByDescending { it.published ?: Long.MIN_VALUE }

    fun <T> cap(rows: List<T>, cap: Int, expanded: Boolean): PodcastsPart<T> =
        PodcastsPart(if (expanded) rows else rows.take(cap), rows.size)

    /** Rows with a date newest first; rows without one keep their order below them. */
    fun <T> newestFirst(rows: List<T>, date: (T) -> Long?): List<T> {
        val (dated, undated) = rows.partition { date(it) != null }
        return dated.sortedByDescending { date(it) } + undated
    }

    /** The sections with a "Show all" button, as keys for the expanded set. */
    object Section {
        const val NEW_EPISODES = "new"
        const val FOLLOWS = "follows"
        const val HOP2 = "hop2"
        const val MENTIONED = "mentioned"
    }
}

/** Sort for discovered rows; input is already in Most shared order. */
object PodcastsFoundSort {
    fun sorted(rows: List<PodcastsFound>, sort: PodcastsSort): List<PodcastsFound> = when (sort) {
        PodcastsSort.MOST_SHARED -> rows
        PodcastsSort.RECENTLY_SHARED -> rows.sortedByDescending { it.people.latest }
        PodcastsSort.NEWEST_EPISODE -> PodcastsPageFilter.newestFirst(rows) { it.newest }
    }
}
