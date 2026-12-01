package com.nostrvault.ui.screens.podcasts

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * "Podcasters to follow" ranking: the shared cases of
 * RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §6 (Apple PodcastPeopleRankingTests.swift,
 * web podcast-people.test.js pin the same).
 */
class PodcastPeopleRankingTest {
    private fun k(c: Char) = c.toString().repeat(64)
    private val a = k('a')
    private val b = k('b')
    private val c = k('c')
    private val d = k('d')

    private fun rank(vararg shows: PodcastPeopleShow, me: String? = null, follows: Set<String> = emptySet(), blocked: Set<String> = emptySet(), cap: Int = PodcastPeopleRanking.CAP) =
        PodcastPeopleRanking.rank(shows.toList(), me, follows, blocked, cap)

    @Test
    fun case1_upperAndLowerCaseAreOnePersonInLowercase() {
        val r = rank(PodcastPeopleShow(sharers = listOf(a.uppercase())), PodcastPeopleShow(sharers = listOf(a, b)))
        assertEquals(listOf(PodcastPerson(a, 2), PodcastPerson(b, 1)), r)
    }

    @Test
    fun case2_sharerSignerAndHostOfOneShowCountsOnce() {
        val r = rank(PodcastPeopleShow(sharers = listOf(a), signer = a, hosts = listOf(a, b)))
        assertEquals(listOf(PodcastPerson(a, 1), PodcastPerson(b, 1)), r)
    }

    @Test
    fun case3_meFollowsAndBlockedAreLeftOut() {
        val show = PodcastPeopleShow(sharers = listOf(a, b, c, d))
        val r = rank(show, me = a, follows = setOf(b.uppercase()), blocked = setOf(c))
        // Only d is left: fewer than 2, so the shelf hides.
        assertTrue(r.isEmpty())
        val e = k('e')
        assertEquals(listOf(d, e), rank(PodcastPeopleShow(sharers = listOf(a, b, c, d, e)), me = a, follows = setOf(b), blocked = setOf(c)).map { it.pubkey })
    }

    @Test
    fun case4_moreShowsRankFirst() {
        val r = rank(
            PodcastPeopleShow(sharers = listOf(a, b)),
            PodcastPeopleShow(sharers = listOf(a, c)),
            PodcastPeopleShow(sharers = listOf(a, c)),
        )
        assertEquals(listOf(PodcastPerson(a, 3), PodcastPerson(c, 2), PodcastPerson(b, 1)), r)
    }

    @Test
    fun case5_tiesKeepFirstSeenOrder() {
        // Show order, then sharers, signer, hosts.
        val r = rank(PodcastPeopleShow(sharers = listOf(c), signer = b, hosts = listOf(a)), PodcastPeopleShow(sharers = listOf(d)))
        assertEquals(listOf(c, b, a, d), r.map { it.pubkey })
    }

    @Test
    fun case6_fewerThanTwoPeopleIsEmpty() {
        assertTrue(rank().isEmpty())
        assertTrue(rank(PodcastPeopleShow(sharers = listOf(a)), PodcastPeopleShow(signer = a)).isEmpty())
    }

    @Test
    fun case7_capKeepsTheFirst20() {
        val keys = (1..25).map { "%064x".format(it) }
        val r = rank(PodcastPeopleShow(sharers = keys))
        assertEquals(20, r.size)
        assertEquals(keys.take(20), r.map { it.pubkey })
        assertEquals(3, rank(PodcastPeopleShow(sharers = keys), cap = 3).size)
    }

    @Test
    fun case8_notA64HexKeyIsDropped() {
        val r = rank(PodcastPeopleShow(sharers = listOf("", "npub1" + "q".repeat(58), "abc", "g".repeat(64), a, b), signer = ""))
        assertEquals(listOf(a, b), r.map { it.pubkey })
    }

    @Test
    fun showsComeFromDiscoveredRows() {
        val show = com.nostrvault.data.podcast.DiscoveredNostrShow(
            pubkey = a, hosts = listOf(b),
            people = com.nostrvault.data.podcast.PodcastDiscoveryPeople(listOf(c)),
        )
        val feed = com.nostrvault.data.podcast.DiscoveredPodcastFeed("https://x/feed", people = com.nostrvault.data.podcast.PodcastDiscoveryPeople(listOf(d)))
        assertEquals(
            listOf(PodcastPeopleShow(listOf(c), a, listOf(b)), PodcastPeopleShow(listOf(d))),
            PodcastPeopleRanking.shows(listOf(PodcastsFound.Nostr(show), PodcastsFound.Feed(feed, null))),
        )
    }
}
