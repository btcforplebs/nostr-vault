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
 * The Podcasts page's shelves, search and "Show all" caps
 * (RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2). Apple: PodcastsPageFilterTests.swift.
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
        expanded: Set<String> = emptySet(),
        skip: PodcastsPeopleSkip = PodcastsPeopleSkip(),
    ) = PodcastsPageFilter.build(mine, found, { feeds[it] }, query, expanded, skip = skip)

    @Test
    fun searchNeedsEveryWordIgnoringCase() {
        assertTrue(PodcastsPageFilter.matches("  ", listOf("x")))
        assertTrue(PodcastsPageFilter.matches("bitcoin AUDIBLE", listOf("Bitcoin Audible", null)))
        assertTrue(PodcastsPageFilter.matches("guy audible", listOf("Bitcoin Audible", "Guy Swann")))
        assertFalse(PodcastsPageFilter.matches("bitcoin rock", listOf("Bitcoin Audible")))
    }

    @Test
    fun discoveredRowsSplitByRingAndCap() {
        val shows = (1..14).map { nostr(it, "Web $it", web) } + (15..28).map { nostr(it, "Hop $it", hop2) }
        val page = build(found = PodcastDiscoveryResult(shows = shows))
        assertEquals(12, page.follows.rows.size)
        assertEquals(14, page.follows.total)
        assertTrue(page.follows.hasMore)
        assertEquals(12, page.tryNew.rows.size)
        assertEquals(14, page.tryNew.total)
        assertTrue(page.tryNew.rows.all { it.people.ring == hop2 })

        val open = build(found = PodcastDiscoveryResult(shows = shows), expanded = setOf(PodcastsPageFilter.Section.FOLLOWS))
        assertEquals(14, open.follows.rows.size)
        assertFalse(open.follows.hasMore)
        assertEquals(12, open.tryNew.rows.size)
    }

    @Test
    fun peopleShelfRanksSharersSignersAndHostsYouDontFollow() {
        val me = "%064x".format(900)
        val friend = "%064x".format(901)
        val host = "%064x".format(902)
        val shows = listOf(
            nostr(1, "A", web).let { it.copy(hosts = listOf(host, friend), people = PodcastDiscoveryPeople(listOf(me, friend), web)) },
            nostr(2, "B", hop2).let { it.copy(hosts = listOf(host), people = PodcastDiscoveryPeople(listOf("%064x".format(903)), hop2)) },
        )
        val people = build(found = PodcastDiscoveryResult(shows = shows), skip = PodcastsPeopleSkip(me = me, follows = setOf(friend))).people
        // host is in both shows; the two show keys and B's sharer once each; me and the follow are left out.
        assertEquals(PodcastPerson(host, 2), people.first())
        assertEquals(listOf("%064x".format(1), "%064x".format(903), "%064x".format(2)), people.drop(1).map { it.pubkey })
        assertFalse(people.any { it.pubkey == me || it.pubkey == friend })
        assertEquals(4, people.size)
    }

    @Test
    fun mentionsAreNotOnThePage() {
        val found = PodcastDiscoveryResult(
            mentions = listOf(PodcastMention(PodcastId.Episode("x"), hint = "https://fountain.fm/x", people = people(web, 1))),
        )
        val page = build(found = found)
        assertTrue(page.isEmpty)
        assertTrue(page.discoveryEmpty)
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
    }

    @Test
    fun newEpisodesAddFollowsNostrShowsButNotHop2() {
        val a = parsed("Alpha", 100, 400)
        val mine = PodcastsMyShow.of(listOf(PodcastSubscription.Feed("https://a/feed")), feed = { a }, nostr = { null })
        val found = PodcastDiscoveryResult(shows = listOf(nostr(1, "Web", web, episodeAt = 500), nostr(2, "Hop", hop2, episodeAt = 900)))
        val page = build(mine, found)
        assertEquals(listOf(500L, 400L, 100L), page.newEpisodes.rows.map { it.published })
    }
}
