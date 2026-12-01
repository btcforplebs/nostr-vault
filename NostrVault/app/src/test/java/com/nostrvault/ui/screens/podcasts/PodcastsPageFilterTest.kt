package com.nostrvault.ui.screens.podcasts

import com.nostrvault.data.podcast.DiscoveredNostrShow
import com.nostrvault.data.podcast.DiscoveredPodcastFeed
import com.nostrvault.data.podcast.NostrPodcastEpisode
import com.nostrvault.data.podcast.PodcastDiscoveryPeople
import com.nostrvault.data.podcast.PodcastDiscoveryResult
import com.nostrvault.data.podcast.PodcastDiscoveryRing
import com.nostrvault.data.podcast.PodcastEpisode
import com.nostrvault.data.podcast.PodcastFeed
import com.nostrvault.data.podcast.PodcastId
import com.nostrvault.data.podcast.PodcastMention
import com.nostrvault.data.podcast.PodcastSubscription
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Podcasts page's search, Show, Sort and "Show all" caps
 * (RESEARCH/NV_PODCASTS_PAGE_UX_2026_12_01.md §2). Apple: PodcastsPageFilterTests.swift.
 */
class PodcastsPageFilterTest {
    private val web = PodcastDiscoveryRing.WEB
    private val hop2 = PodcastDiscoveryRing.CIRCLE

    private fun people(ring: PodcastDiscoveryRing, latest: Long, n: Int = 1) =
        PodcastDiscoveryPeople((1..n).map { "%064x".format(it + latest) }, ring, latest)

    private fun nostr(key: Int, title: String, ring: PodcastDiscoveryRing, latest: Long = 0, episodeAt: Long? = null) =
        DiscoveredNostrShow(
            pubkey = "%064x".format(key), title = title, people = people(ring, latest),
            episodes = episodeAt?.let { listOf(NostrPodcastEpisode("e$key", 54, "%064x".format(key), "Ep", audioUrl = "https://a/$key.mp3", published = it)) }.orEmpty(),
        )

    private fun feedRow(url: String, ring: PodcastDiscoveryRing, latest: Long = 0) = DiscoveredPodcastFeed(url, people = people(ring, latest))

    private fun parsed(title: String, vararg dates: Long, blocked: Boolean = false) = PodcastFeed(
        title = title, author = "$title Author", isBlocked = blocked,
        episodes = dates.mapIndexed { i, d -> PodcastEpisode("$title $i", guid = "$title-$i", enclosureUrl = "https://a/$title$i.mp3", published = d) },
    )

    private fun build(
        mine: List<PodcastsMyShow> = emptyList(),
        found: PodcastDiscoveryResult = PodcastDiscoveryResult(),
        feeds: Map<String, PodcastFeed> = emptyMap(),
        query: String = "",
        show: PodcastsShow = PodcastsShow.ALL,
        sort: PodcastsSort = PodcastsSort.MOST_SHARED,
        expanded: Set<String> = emptySet(),
    ) = PodcastsPageFilter.build(mine, found, { feeds[it] }, query, show, sort, expanded)

    @Test
    fun searchNeedsEveryWordIgnoringCase() {
        assertTrue(PodcastsPageFilter.matches("  ", listOf("x")))
        assertTrue(PodcastsPageFilter.matches("bitcoin AUDIBLE", listOf("Bitcoin Audible", null)))
        assertTrue(PodcastsPageFilter.matches("guy audible", listOf("Bitcoin Audible", "Guy Swann")))
        assertFalse(PodcastsPageFilter.matches("bitcoin rock", listOf("Bitcoin Audible")))
    }

    @Test
    fun discoveredRowsSplitByRingAndCap() {
        val shows = (1..10).map { nostr(it, "Web $it", web) } + (11..17).map { nostr(it, "Hop $it", hop2) }
        val page = build(found = PodcastDiscoveryResult(shows = shows))
        assertEquals(8, page.follows.rows.size)
        assertEquals(10, page.follows.total)
        assertTrue(page.follows.hasMore)
        assertEquals(5, page.hop2.rows.size)
        assertEquals(7, page.hop2.total)
        assertTrue(page.hop2.rows.all { it.people.ring == hop2 })

        val open = build(found = PodcastDiscoveryResult(shows = shows), expanded = setOf(PodcastsPageFilter.Section.FOLLOWS))
        assertEquals(10, open.follows.rows.size)
        assertFalse(open.follows.hasMore)
        assertEquals(5, open.hop2.rows.size)
    }

    @Test
    fun showChoiceHidesOtherSections() {
        val found = PodcastDiscoveryResult(
            shows = listOf(nostr(1, "A", web), nostr(2, "B", hop2)),
            mentions = listOf(
                PodcastMention(PodcastId.Episode("x"), hint = "https://fountain.fm/x", people = people(web, 1)),
                PodcastMention(PodcastId.Episode("y"), hint = "https://fountain.fm/y", people = people(hop2, 1)),
            ),
        )
        val mine = listOf(PodcastsMyShow(PodcastSubscription.Feed("https://m/feed"), "Mine"))
        val onlyMine = build(mine, found, show = PodcastsShow.MINE)
        assertEquals(1, onlyMine.myShows.size)
        assertEquals(0, onlyMine.follows.total + onlyMine.hop2.total + onlyMine.mentions.total)

        val follows = build(mine, found, show = PodcastsShow.FOLLOWS)
        assertTrue(follows.myShows.isEmpty())
        assertFalse(follows.showMine)
        assertEquals(1, follows.follows.total)
        assertEquals(0, follows.hop2.total)
        assertEquals("x", follows.mentions.rows.single().podcastId.guid)

        val hop = build(mine, found, show = PodcastsShow.HOP2)
        assertEquals(1, hop.hop2.total)
        assertEquals("y", hop.mentions.rows.single().podcastId.guid)
    }

    @Test
    fun searchReadsParsedFeedTitleAndHostAndLeavesBlockedOut() {
        val found = PodcastDiscoveryResult(
            feeds = listOf(
                feedRow("https://feeds.example.com/a.xml", web),
                feedRow("https://www.other.net/b.xml", web),
                feedRow("https://blocked.org/c.xml", web),
            ),
        )
        val feeds = mapOf(
            "https://feeds.example.com/a.xml" to parsed("Rabbit Hole"),
            "https://blocked.org/c.xml" to parsed("Hidden", blocked = true),
        )
        assertEquals(2, build(found = found, feeds = feeds).follows.total)
        assertEquals("feed:https://feeds.example.com/a.xml", build(found = found, feeds = feeds, query = "rabbit").follows.rows.single().key)
        // Not loaded yet: the host still matches.
        assertEquals("feed:https://www.other.net/b.xml", build(found = found, feeds = feeds, query = "other.net").follows.rows.single().key)
        assertTrue(build(found = found, feeds = feeds, query = "hidden").isEmpty)
    }

    @Test
    fun sortsRecentlySharedAndNewestEpisode() {
        val found = PodcastDiscoveryResult(
            shows = listOf(
                nostr(1, "Most", web, latest = 10, episodeAt = null),
                nostr(2, "Recent", web, latest = 300, episodeAt = 50),
                nostr(3, "NewEp", web, latest = 20, episodeAt = 900),
            ),
        )
        val titles = { s: PodcastsSort -> build(found = found, sort = s).follows.rows.map { (it as PodcastsFound.Nostr).show.title } }
        assertEquals(listOf("Most", "Recent", "NewEp"), titles(PodcastsSort.MOST_SHARED))
        assertEquals(listOf("Recent", "NewEp", "Most"), titles(PodcastsSort.RECENTLY_SHARED))
        // Rows with no known episode keep Most shared order below the dated ones.
        assertEquals(listOf("NewEp", "Recent", "Most"), titles(PodcastsSort.NEWEST_EPISODE))
    }

    @Test
    fun newEpisodesAreNewestFirstAcrossShowsAndCapped() {
        val a = parsed("Alpha", 100, 400, 700)
        val b = parsed("Beta", 200, 500, 800, 900)
        val mine = PodcastsMyShow.of(
            listOf(PodcastSubscription.Feed("https://a/feed"), PodcastSubscription.Feed("https://b/feed"), PodcastSubscription.Show("%064x".format(9))),
            feed = { mapOf("https://a/feed" to a, "https://b/feed" to b)[it] },
            nostr = { null },
        )
        assertEquals(listOf("Alpha", "Beta", "Podcast on Nostr"), mine.map { it.title })
        val page = build(mine)
        assertEquals(7, page.newEpisodes.total)
        assertEquals(listOf(900L, 800L, 700L, 500L, 400L), page.newEpisodes.rows.map { it.published })
        assertEquals(listOf("Beta 2"), build(mine, query = "beta 2").newEpisodes.rows.map { it.title })
        // My shows sort by their newest episode under Newest episode; an unloaded show stays last.
        assertEquals(listOf("Beta", "Alpha", "Podcast on Nostr"), build(mine, sort = PodcastsSort.NEWEST_EPISODE).myShows.map { it.title })
    }
}
