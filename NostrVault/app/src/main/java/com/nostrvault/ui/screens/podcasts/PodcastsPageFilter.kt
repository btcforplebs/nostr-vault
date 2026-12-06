package com.nostrvault.ui.screens.podcasts

import com.nostrvault.data.podcast.DiscoveredNostrShow
import com.nostrvault.data.podcast.DiscoveredPodcastFeed
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastDiscoveryPeople
import com.nostrvault.data.podcast.PodcastDiscoveryResult
import com.nostrvault.data.podcast.PodcastDiscoveryRing
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastFeed
import com.nostrvault.data.podcast.PodcastSubscription
import java.net.URI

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

/** Everything the Podcasts page draws, after search, in shelf order. Empty parts are hidden. */
data class PodcastsPageContent(
    val follows: PodcastsPart<PodcastsFound>,
    /** "Boosted by people you follow" ([PodcastBoostTiles]). */
    val boosted: PodcastsPart<PodcastBoostTile> = PodcastsPart(emptyList(), 0),
    val people: List<PodcastPerson>,
    val tryNew: PodcastsPart<PodcastsFound>,
    val newEpisodes: PodcastsPart<PodcastEpisodeRef>,
    val myShows: List<PodcastsMyShow>,
) {
    /** Nothing found through your follows: shelves 1-3 are all empty. */
    val discoveryEmpty: Boolean get() = follows.total == 0 && boosted.total == 0 && people.isEmpty() && tryNew.total == 0

    /** True when nothing at all matched. */
    val isEmpty: Boolean get() = discoveryEmpty && myShows.isEmpty() && newEpisodes.total == 0
}

/** Who the people shelf leaves out: you, your follows, your blocks. */
data class PodcastsPeopleSkip(
    val me: String? = null,
    val follows: Set<String> = emptySet(),
    val blocked: Set<String> = emptySet(),
)

/**
 * The Podcasts page's shelves (RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2):
 * split by ring, capped, searched, as one pure function so its tests pin the
 * same cases on every platform. Search only looks at what the app already has
 * (no directory, no proxy: Logen 2026-11-25). Apple twin: PodcastsPageFilter.swift;
 * web: podcasts-page-model.js.
 */
object PodcastsPageFilter {
    const val NEW_EPISODES_CAP = 5
    const val FOLLOWS_CAP = 12
    const val TRY_NEW_CAP = 12
    const val BOOSTED_CAP = 12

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
        expanded: Set<String> = emptySet(),
        names: (String) -> String? = { null },
        skip: PodcastsPeopleSkip = PodcastsPeopleSkip(),
        feedFailed: (String) -> Boolean = { false },
    ): PodcastsPageContent {
        // Discovered rows: Nostr shows then RSS feeds, each already ranked; feeds a publisher blocked are left out.
        val rows = found.shows.map { PodcastsFound.Nostr(it) } +
            found.feeds.map { PodcastsFound.Feed(it, feeds(it.url)) }.filter { it.parsed?.isBlocked != true }
        val matching = rows.filter { matches(query, fields(it, names)) }
        val web = matching.filter { it.people.ring == PodcastDiscoveryRing.WEB }
        val circle = matching.filter { it.people.ring == PodcastDiscoveryRing.CIRCLE }
        val people = PodcastPeopleRanking.rank(PodcastPeopleRanking.shows(matching), skip.me, skip.follows, skip.blocked)

        // New episodes: your shows' plus your follows' Nostr shows' (already fetched by discovery).
        val followsEpisodes = web.filterIsInstance<PodcastsFound.Nostr>()
            .flatMap { r -> r.show.episodes.mapNotNull { PodcastEpisodeRef.of(it, r.show) } }
            .filter { matches(query, listOf(it.title, it.showTitle)) }
        val newEpisodes = (episodes(mine, query) + followsEpisodes)
            .distinctBy { it.playKey }
            .sortedByDescending { it.published ?: Long.MIN_VALUE }

        return PodcastsPageContent(
            follows = cap(web, FOLLOWS_CAP, Section.FOLLOWS in expanded),
            boosted = cap(boosted(mine, found, feeds, query, names, feedFailed), BOOSTED_CAP, Section.BOOSTED in expanded),
            people = people,
            tryNew = cap(circle, TRY_NEW_CAP, Section.TRY_NEW in expanded),
            newEpisodes = cap(newEpisodes, NEW_EPISODES_CAP, Section.NEW_EPISODES in expanded),
            myShows = mine.filter { matches(query, listOf(it.title, it.author)) },
        )
    }

    /**
     * Boosted rows as tiles, resolved against the feeds the page knows (your
     * shows and shared feeds) and discovery's Nostr episodes; searched on the
     * title, the boosters' words and names.
     */
    fun boosted(
        mine: List<PodcastsMyShow>,
        found: PodcastDiscoveryResult,
        feeds: (String) -> PodcastFeed?,
        query: String,
        names: (String) -> String?,
        feedFailed: (String) -> Boolean = { false },
    ): List<PodcastBoostTile> {
        if (found.boosted.isEmpty()) return emptyList()
        val urls = mine.mapNotNull { (it.item as? PodcastSubscription.Feed)?.url } + found.feeds.map { it.url }
        val byGuid = PodcastBoostTiles.feedsByGuid(urls, feeds)
        val nostr = PodcastBoostTiles.nostrEpisodesByGuid(found.shows)
        return found.boosted
            .map { PodcastBoostTiles.tile(it, byGuid, nostr, feeds, feedFailed) }
            .filter { t -> matches(query, listOf(t.title) + t.row.messages.map { it.text } + t.row.boosters.map(names)) }
    }

    /** Latest episodes across your shows, newest first, each once; matched on episode or show title. */
    fun episodes(mine: List<PodcastsMyShow>, query: String): List<PodcastEpisodeRef> =
        mine.flatMap { it.episodes }
            .distinctBy { it.playKey }
            .filter { matches(query, listOf(it.title, it.showTitle)) }
            .sortedByDescending { it.published ?: Long.MIN_VALUE }

    fun <T> cap(rows: List<T>, cap: Int, expanded: Boolean): PodcastsPart<T> =
        PodcastsPart(if (expanded) rows else rows.take(cap), rows.size)

    /** The shelves with a "Show all" button, as keys for the expanded set. */
    object Section {
        const val NEW_EPISODES = "new"
        const val FOLLOWS = "follows"
        const val TRY_NEW = "try"
        const val BOOSTED = "boosted"
    }
}
