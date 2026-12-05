package com.nostrvault.data.podcast

import com.nostrvault.data.model.WebGate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twin of MediaLogicTests/PodcastDiscoveryTests.swift. */
class PodcastDiscoveryTest {
    private fun key(c: Char) = c.toString().repeat(64)
    private val me = key('0')
    private val follow = key('1')
    private val hop2 = key('2')
    private val stranger = key('3')
    private val showKey = key('4')
    private val blockedKey = key('5')

    private val gate = PodcastGate(WebGate.Web(own = setOf(me), web = setOf(follow), loose = setOf(hop2)), setOf(blockedKey))

    private var serial = 0
    private fun ev(kind: Int, by: String, at: Long = 1_000, tags: List<List<String>> = emptyList(), content: String = "", id: String? = null): PodcastDiscoveryEvent {
        serial++
        return PodcastDiscoveryEvent(id ?: "ev$serial", by, at, kind, tags, content)
    }

    private fun fountainNote(by: String, episode: String, show: String = "show-guid", client: String = "Fountain", at: Long = 1_000) =
        ev(1, by, at, listOf(
            listOf("i", "podcast:item:guid:$episode", "https://fountain.fm/episode/$episode"),
            listOf("k", "podcast:item:guid"),
            listOf("i", "podcast:guid:$show", "https://fountain.fm/show/x"),
            listOf("k", "podcast:guid"),
            listOf("client", client),
        ), "Listening to this")

    // ---- Gate

    @Test
    fun onlyWebAndHop2CountAndWebRanksFirst() {
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(
            fountainNote(stranger, "s"),
            fountainNote(hop2, "h"),
            fountainNote(follow, "f"),
            fountainNote(blockedKey, "f"),
        ))
        val r = index.result(gate)
        assertEquals(listOf(PodcastId.Episode("f"), PodcastId.Episode("h")), r.mentions.map { it.podcastId })
        assertEquals(PodcastDiscoveryRing.WEB, r.mentions[0].people.ring)
        assertEquals("a blocked person adds nothing", listOf(follow), r.mentions[0].people.pubkeys)
        assertEquals(PodcastDiscoveryRing.CIRCLE, r.mentions[1].people.ring)
        assertEquals(PodcastId.Show("show-guid"), r.mentions[0].showId)
        assertEquals("https://fountain.fm/episode/f", r.mentions[0].hint)
    }

    @Test
    fun rejudgesWithoutRefetchWhenTheWebChanges() {
        val index = PodcastDiscoveryIndex()
        index.ingest(fountainNote(stranger, "s"))
        assertTrue(index.result(gate).mentions.isEmpty())
        val wider = PodcastGate(WebGate.Web(own = setOf(me), web = setOf(follow, stranger)))
        assertEquals(listOf(PodcastId.Episode("s")), index.result(wider).mentions.map { it.podcastId })
        // And a block takes it away again, still without a refetch.
        assertTrue(index.result(wider.copy(blocked = setOf(stranger))).mentions.isEmpty())
    }

    @Test
    fun circleOnlyRowsAreRationed() {
        val index = PodcastDiscoveryIndex()
        for (n in 0 until 30) index.ingest(fountainNote(hop2, "h$n"))
        // capLoose: one row per author for loose rows.
        assertEquals(1, index.result(gate).mentions.size)
    }

    @Test
    fun moreMentionersRankHigher() {
        val index = PodcastDiscoveryIndex()
        val other = key('6')
        index.ingest(listOf(
            fountainNote(follow, "one", at = 2_000),
            fountainNote(follow, "two", at = 1_000),
            fountainNote(other, "two", at = 1_000),
        ))
        val r = index.result(PodcastGate(WebGate.Web(own = setOf(me), web = setOf(follow, other))))
        assertEquals(listOf(PodcastId.Episode("two"), PodcastId.Episode("one")), r.mentions.map { it.podcastId })
        assertEquals(2, r.mentions[0].people.count)
        assertEquals(2, r.mentions[0].noteIds.size)
    }

    // ---- Spam

    @Test
    fun boostBotsAndJunkAreDropped() {
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(
            fountainNote(follow, "a", client = "BoostMeBuddy"),
            fountainNote(follow, "b", client = "Boostr_Bot"),
            fountainNote(follow, "c", client = "bullishBoosts"),
            fountainNote(follow, "d", client = "SomeNewBoostThing"),
            fountainNote(follow, "e", client = "localbitcoiners"),
            fountainNote(follow, "ffffffff-ffff-ffff-ffff-ffffffffffff"),
            ev(1, follow, tags = listOf(listOf("i", "podcast:item:guid:g"), listOf("r", "https://example.com/x"))),
            fountainNote(follow, "real"),
        ))
        assertEquals(listOf(PodcastId.Episode("real")), index.result(gate).mentions.map { it.podcastId })
    }

    @Test
    fun showOnlyNoteMentionsTheShow() {
        val index = PodcastDiscoveryIndex()
        index.ingest(ev(1, follow, tags = listOf(listOf("i", "podcast:guid:abc"), listOf("k", "podcast:guid"))))
        val m = index.result(gate).mentions
        assertEquals(listOf(PodcastId.Show("abc")), m.map { it.podcastId })
        assertNull(m[0].showId)
    }

    // ---- 10054

    @Test
    fun favoritesGiveFeedsAndShowsNewestListWins() {
        val index = PodcastDiscoveryIndex()
        index.ingest(ev(10054, follow, at = 1, tags = listOf(listOf("url", "https://old.example/rss"))))
        index.ingest(ev(10054, follow, at = 2, tags = listOf(
            listOf("d", "favorite-podcasts"),
            listOf("url", "https://feeds.libsyn.com/587535/rss"),
            listOf("url", "https://some.host/show-page-not-feed-looking"),
            listOf("url", "javascript:alert(1)"),
            listOf("p", showKey),
            listOf("p", blockedKey),
            listOf("p", "not-a-key"),
        )))
        val r = index.result(gate)
        assertEquals(
            "a chosen url counts even when it doesn't look like a feed; the older list is gone",
            setOf("https://feeds.libsyn.com/587535/rss", "https://some.host/show-page-not-feed-looking"),
            r.feeds.map { it.url }.toSet(),
        )
        assertEquals(setOf(DiscoveredPodcastFeed.Source.FAVORITES), r.feeds.first().sources)
        assertEquals(listOf(showKey), r.shows.map { it.pubkey })
    }

    // ---- NIP-F4 and podstr

    @Test
    fun listedNativeShowGetsMetaAndEpisodesEvenWhenItsKeyIsOutside() {
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(
            ev(10054, follow, tags = listOf(listOf("p", showKey))),
            ev(10154, showKey, tags = listOf(
                listOf("title", "Buidlberg"), listOf("description", "Crypto."),
                listOf("image", "https://img/a.png"), listOf("website", "https://w"),
                listOf("p", key('9'), "host"),
            )),
            ev(54, showKey, at = 5, tags = listOf(
                listOf("title", "#33"), listOf("audio", "https://aether.example/33.mp3", "audio/mpeg", "3735353"),
                listOf("duration", "311"), listOf("published_at", "1795892964"),
                listOf("i", "podcast:item:guid:https://aether.example/ep/33"),
                listOf("r", "https://aether.example/buidlberg/33-page/"),
            )),
            ev(54, showKey, tags = listOf(listOf("title", "no audio"))),
        ))
        val r = index.result(gate)
        assertEquals(1, r.shows.size)
        val s = r.shows[0]
        assertEquals("Buidlberg", s.title)
        assertEquals("no 10064/10164 from the host: not verified", emptyList<String>(), s.hosts)
        assertEquals(listOf(key('9')), s.claimedHosts)
        assertEquals(1, s.episodes.size)
        val e = s.episodes[0]
        assertEquals("https://aether.example/33.mp3", e.audioUrl)
        assertEquals("audio/mpeg", e.mimeType)
        assertEquals(3_735_353L, e.byteSize)
        assertEquals(311, e.duration)
        assertEquals(1_795_892_964L, e.published)
        assertEquals(listOf(PodcastId.Episode("https://aether.example/ep/33")), e.podcastIds)
        assertTrue("an episode web page is not a feed", r.feeds.isEmpty())
    }

    @Test
    fun nativeShowFromStrangerWithNoListingIsHiddenButHostedByFollowIsShown() {
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(
            ev(10154, showKey, tags = listOf(listOf("title", "X"))),
            ev(54, showKey, tags = listOf(listOf("audio", "https://a/1.mp3"))),
        ))
        assertTrue(index.result(gate).shows.isEmpty())
        index.ingest(ev(10154, showKey, at = 2_000, tags = listOf(listOf("title", "X"), listOf("p", follow, "host"))))
        index.ingest(ev(10064, follow, tags = listOf(listOf("p", showKey))))
        assertEquals(listOf("X"), index.result(gate).shows.map { it.title })
        assertEquals(listOf(follow), index.result(gate).shows[0].hosts)
    }

    @Test
    fun fakeHostClaimAddsNoRingAndReadsAsClaim() {
        val fake = listOf(
            ev(10154, showKey, tags = listOf(listOf("title", "Borrowed name"), listOf("p", follow, "host"))),
            ev(54, showKey, tags = listOf(listOf("audio", "https://a/1.mp3"))),
        )
        val index = PodcastDiscoveryIndex().apply { ingest(fake) }
        assertTrue("a host the show names but whose lists don't list it adds no ring", index.result(gate).shows.isEmpty())
        assertEquals(listOf(follow), index.hostsToCheck())
        // The follow lists some other show: still a claim.
        index.ingest(ev(10164, follow, tags = listOf(listOf("p", key('7')))))
        assertTrue(index.result(gate).shows.isEmpty())
        assertTrue(index.hostsToCheck().isEmpty())
        // Listed by someone, so the row is in, but the host stays a claim.
        index.ingest(ev(10054, hop2, tags = listOf(listOf("p", showKey))))
        val s = index.result(gate).shows.single()
        assertEquals(emptyList<String>(), s.hosts)
        assertEquals(listOf(follow), s.claimedHosts)
        assertEquals("only the hop-2 lister counts", PodcastDiscoveryRing.CIRCLE, s.people.ring)
    }

    @Test
    fun hostListEitherKindVerifiesAndNewestAcrossBothWins() {
        fun hosts(vararg lists: PodcastDiscoveryEvent) = PodcastDiscoveryIndex().apply {
            ingest(ev(10154, showKey, tags = listOf(listOf("title", "X"), listOf("p", follow, "host"))))
            ingest(ev(54, showKey, tags = listOf(listOf("audio", "https://a/1.mp3"))))
            ingest(lists.toList())
        }.result(gate).shows.map { it.hosts }
        assertEquals(listOf(listOf(follow)), hosts(ev(10164, follow, tags = listOf(listOf("p", showKey)))))
        assertEquals(emptyList<List<String>>(), hosts(ev(10064, follow, at = 5, tags = listOf(listOf("p", showKey))), ev(10164, follow, at = 6)))
        assertEquals(listOf(listOf(follow)), hosts(ev(10164, follow, at = 6), ev(10064, follow, at = 7, tags = listOf(listOf("p", showKey)))))
    }

    @Test
    fun readersKeepNewest54PerItemGuid() {
        fun g(guid: String) = listOf("i", "podcast:item:guid:$guid")
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(
            ev(10054, follow, tags = listOf(listOf("p", showKey))),
            ev(54, showKey, at = 1, tags = listOf(listOf("title", "Ep 1"), listOf("audio", "https://a/1.mp3"), g("one"))),
            ev(54, showKey, at = 3, tags = listOf(listOf("title", "Ep 1 (fixed)"), listOf("audio", "https://a/1b.mp3"), g("one"))),
            ev(54, showKey, at = 2, tags = listOf(listOf("title", "Ep 2"), listOf("audio", "https://a/2.mp3"), g("two"))),
            ev(54, showKey, at = 4, tags = listOf(listOf("title", "No guid A"), listOf("audio", "https://a/x.mp3"))),
            ev(54, showKey, at = 5, tags = listOf(listOf("title", "No guid B"), listOf("audio", "https://a/y.mp3"))),
        ))
        assertEquals(setOf("Ep 1 (fixed)", "Ep 2", "No guid A", "No guid B"), index.result(gate).shows.single().episodes.map { it.title }.toSet())
    }

    @Test
    fun fakeHostClaimOnShowPage() {
        val real = key('a'); val fake = key('b')
        val s = PodcastNostrShowBuilder.show(showKey, listOf(
            ev(10154, showKey, at = 1, tags = listOf(listOf("title", "X"), listOf("p", real, "host"), listOf("p", fake, "host"))),
            ev(10164, real, at = 1, tags = listOf(listOf("p", showKey))),
            ev(10064, fake, at = 1, tags = listOf(listOf("p", key('c')))),
            ev(54, showKey, at = 1, tags = listOf(listOf("title", "Old cut"), listOf("audio", "https://b/1.mp3"), listOf("i", "podcast:item:guid:u1"))),
            ev(54, showKey, at = 2, tags = listOf(listOf("title", "New cut"), listOf("audio", "https://b/1.mp3"), listOf("i", "podcast:item:guid:u1"))),
        ))
        assertEquals(listOf(real), s.hosts)
        assertEquals(listOf(fake), s.claimedHosts)
        assertEquals(listOf("New cut"), s.episodes.map { it.title })
    }

    @Test
    fun podstrNeedsAudioAndKeepsNewestPerAddress() {
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(
            // xray reuses 30054 for assessments: no audio, not an episode.
            ev(30054, follow, tags = listOf(listOf("d", "assess:1"), listOf("r", "https://www.youtube.com/watch?v=x"))),
            ev(30054, follow, at = 1, tags = listOf(listOf("d", "ep1"), listOf("title", "Old"), listOf("audio", "https://nostr.download/a.m4a", "audio/mp4"))),
            ev(30054, follow, at = 2, tags = listOf(
                listOf("d", "ep1"), listOf("title", "Test"), listOf("audio", "https://nostr.download/a.m4a", "audio/mp4"),
                listOf("pubdate", "Sun, 18 Oct 2026 15:35:43 GMT"), listOf("duration", "8"),
            )),
        ))
        val shows = index.result(gate).shows
        assertEquals(1, shows.size)
        assertEquals(listOf("Test"), shows[0].episodes.map { it.title })
        assertEquals("ep1", shows[0].episodes[0].dTag)
        assertEquals(8, shows[0].episodes[0].duration)
        assertEquals(1_792_337_743L, shows[0].episodes[0].published)
    }

    // ---- RSS links

    @Test
    fun feedLinksFromRTagsAndText() {
        val index = PodcastDiscoveryIndex()
        index.ingest(ev(1, follow,
            tags = listOf(listOf("r", "https://serve.podhome.fm/rss/43a4"), listOf("r", "https://example.com/rss")),
            content = "New show! https://anchor.fm/s/abc/podcast/rss, and https://feeds.example.org/show.xml#top also https://cdn.example/ep.mp3"))
        assertEquals(
            setOf("https://serve.podhome.fm/rss/43a4", "https://anchor.fm/s/abc/podcast/rss", "https://feeds.example.org/show.xml"),
            index.result(gate).feeds.map { it.url }.toSet(),
        )
    }

    @Test
    fun feedLinkHeuristic() {
        assertNotNull(PodcastFeedLink.feedUrl("https://feeds.megaphone.fm/PHTE1735028597"))
        assertNotNull(PodcastFeedLink.feedUrl("https://www.spreaker.com/show/5828320/episodes/feed"))
        assertNotNull(PodcastFeedLink.feedUrl("https://sasquatchchronicles.libsyn.com/rss"))
        assertNull(PodcastFeedLink.feedUrl("https://fountain.fm/episode/EaHB9ck33Gty4DwIfzNX"))
        assertNull(PodcastFeedLink.feedUrl("https://feeds.fountain.fm/x/ORIGINAL.mp3"))
        assertNull(PodcastFeedLink.feedUrl("ftp://feeds.example/rss"))
    }

    @Test
    fun realLiveShapes() {
        assertTrue(PodcastSpamFilter.isBotClient("BoostMeBitch"))
        assertFalse(PodcastSpamFilter.isBotClient("Fountain"))
        assertFalse(PodcastSpamFilter.isFakeGuid("917393e3-1b1e-5cef-ace4-edaa54e1f810"))
        assertTrue(PodcastSpamFilter.isFakeGuid("gggggggg-gggg"))
        assertFalse("short GUIDs are not judged", PodcastSpamFilter.isFakeGuid("f"))
    }

    @Test
    fun relayFilterJson() {
        assertEquals(
            """{"kinds":[1],"authors":["a","b"],"#k":["podcast:item:guid","podcast:guid"],"limit":500}""",
            PodcastDiscovery.filter(listOf(1), authors = listOf("a", "b"), k = PodcastDiscovery.PODCAST_TAG_KINDS, limit = 500),
        )
        assertEquals("""{"kinds":[10054,10154,54,30054],"limit":300}""", PodcastDiscovery.filter(PodcastDiscoveryKind.LISTS, limit = 300))
    }
}
