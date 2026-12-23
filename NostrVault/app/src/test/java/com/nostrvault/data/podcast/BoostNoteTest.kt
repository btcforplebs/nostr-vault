package com.nostrvault.data.podcast

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twin of Apple BoostNoteTests (#3960, #3974): same vectors. */
class BoostNoteTest {
    /** The OnlyBoosts note from Logen's example (nevent … ced0b69e). */
    private val content = """
        https://onlyboosts.social/assets/note-banner-boost-2026-12.png
        ⚡Just boosted 121 sats 📱 via OnlyBoosts Radio
        💬 "digging this track by @haleen"

        🎙️ Sense Of Awe • Sense Of Awe
        🎵 Sense Of Awe - Haleen
        https://onlyboosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81
    """.trimIndent()
    private val tags: List<List<String>> = listOf(
        listOf("t", "boost"), listOf("t", "podcast"), listOf("client", "OnlyBoosts Radio"),
        listOf("r", "https://onlyboosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81"),
        listOf("i", "podcast:guid:1d384fbd-19e7-593c-a236-b070b454c03b"), listOf("k", "podcast:guid"),
        listOf("i", "podcast:item:guid:ec63b782-0781-4268-bd47-753cc8467a81"), listOf("k", "podcast:item:guid"),
        listOf("amount", "121000"),
    )
    private val page = "https://onlyboosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81"

    private fun ep(title: String, guid: String?) = PodcastEpisode(title = title, guid = guid)

    @Test fun parsesTaggedOnlyBoostsNote() {
        val boost = BoostNote.parse(tags, content)!!
        assertEquals("1d384fbd-19e7-593c-a236-b070b454c03b", boost.showGuid)
        assertEquals("ec63b782-0781-4268-bd47-753cc8467a81", boost.itemGuid)
        assertEquals(page, boost.pageUrl)
        assertEquals("Sense Of Awe - Haleen", boost.trackLine)
        assertEquals("Sense Of Awe", boost.showTitle)
        assertEquals("Sense Of Awe", boost.episodeTitle)
        assertEquals("Sense Of Awe - Haleen", boost.label)
        assertTrue(boost.owns(page))
        assertTrue(boost.owns("https://OnlyBoosts.social/episode/ec63b782-0781-4268-bd47-753cc8467a81/"))
        assertFalse(boost.owns("https://onlyboosts.social/episode/other"))
    }

    @Test fun untaggedNoteFallsBackToLines() {
        val boost = BoostNote.parse(emptyList(), content)!!
        assertNull(boost.showGuid)
        assertNull(boost.itemGuid)
        assertEquals("the last non-image link in the text", page, boost.pageUrl)
        assertEquals("Sense Of Awe - Haleen", boost.trackLine)
    }

    @Test fun ordinaryNotesAreNotBoosts() {
        assertNull("no boost wording or tag", BoostNote.parse(emptyList(), "Listening to 🎵 great stuff https://example.com"))
        assertNull("nothing to play", BoostNote.parse(listOf(listOf("t", "boost")), "Just boosted! https://example.com"))
        assertNull(
            "no page and no show GUID to find it from",
            BoostNote.parse(listOf(listOf("t", "boost"), listOf("i", "podcast:item:guid:x")), "Just boosted 🎵 Song"),
        )
        assertNull(
            "a podcast tag with no sign of payment",
            BoostNote.parse(listOf(listOf("i", "podcast:guid:abc"), listOf("k", "podcast:guid")), "Great show"),
        )
        assertNull(BoostNote.find(listOf(listOf("t", "music")), "Nice track https://example.com"))
        assertNull("only https pages", BoostNote.parse(listOf(listOf("t", "boost"), listOf("r", "http://insecure.example/ep")), "🎵 Song"))
    }

    @Test fun matchesEpisodeByGuidOrTitle() {
        val tagged = BoostNote.parse(tags, content)!!
        assertTrue(tagged.matches(ep("Something else", "ec63b782-0781-4268-bd47-753cc8467a81")))
        assertFalse("a GUID note never matches by title", tagged.matches(ep("Sense Of Awe", "other")))
        val untagged = BoostNote.parse(emptyList(), content)!!
        assertTrue(untagged.matches(ep("Sense Of Awe", "x")))
        assertTrue(untagged.matches(ep("sense of awe", null)))
        assertFalse(untagged.matches(ep("Sense", null)))
    }

    @Test fun showMustCarryTheNotesGuid() {
        val boost = BoostNote.parse(tags, content)!!
        assertTrue(boost.isShow(PodcastFeed(title = "Sense Of Awe", declaredGuid = "1D384FBD-19E7-593C-A236-B070B454C03B")))
        assertFalse("a page can't point the row at another feed", boost.isShow(PodcastFeed(title = "x", declaredGuid = "someone-elses-show")))
        assertFalse(boost.isShow(PodcastFeed(title = "x", feedUrl = "https://feeds.example/show.xml")))
    }

    @Test fun feedLinkOnPage() {
        val html = """
            <head><link rel="icon" href="/x.png">
            <link rel="alternate" type="application/rss+xml" title="Sense Of Awe" href="https://feeds.fountain.fm/Y3LcNBS2ko70VB7pwefK" />
            </head>
        """.trimIndent()
        assertEquals("https://feeds.fountain.fm/Y3LcNBS2ko70VB7pwefK", BoostPageFeedLink.feedUrl(html, page))
        val relative = "<link href='/feed.xml' type='application/rss+xml' rel='alternate'>"
        assertEquals("https://onlyboosts.social/feed.xml", BoostPageFeedLink.feedUrl(relative, page))
        assertNull(BoostPageFeedLink.feedUrl("<link rel=\"alternate\" type=\"application/rss+xml\" href=\"http://feeds.example/x\">", page))
        assertNull(BoostPageFeedLink.feedUrl("<link rel=\"stylesheet\" href=\"a.css\">", page))
    }

    @Test fun feedGuidBoundToUrl() {
        // Logen's example: Fountain declares the UUIDv5 of its own URL.
        val real = PodcastFeed(title = "Sense Of Awe", declaredGuid = "1d384fbd-19e7-593c-a236-b070b454c03b")
        assertTrue(real.guidIsBound("https://feeds.fountain.fm/Y3LcNBS2ko70VB7pwefK"))
        // The same claim from another URL is only a claim (Tron's spoof).
        assertFalse(real.guidIsBound("https://a.evil.example/feed"))
        assertTrue("its GUID is derived from the URL", PodcastFeed(title = "No GUID").guidIsBound("https://a.evil.example/feed"))
    }

    @Test fun pageImage() {
        val html = """
            <meta http-equiv="Content-Security-Policy" content="default-src 'self'">
            <meta property="og:image" content="https://feeds.fountain.fm/x/cover.jpg" />
        """.trimIndent()
        assertEquals("https://feeds.fountain.fm/x/cover.jpg", BoostPageFeedLink.imageUrl(html, page))
        assertNull(BoostPageFeedLink.imageUrl("<meta property=\"og:image\" content=\"http://x/y.jpg\">", page))
    }

    /** Boost Me Bitch, signed out: show only (an album), the page in the text without "https://". */
    @Test fun boostMeBitchShowOnlyNote() {
        val tags = listOf(
            listOf("i", "podcast:guid:14161bc7-6290-4ecf-b516-c52cd28f6025", "https://www.boostmebitch.com/?podcast=14161bc7-6290-4ecf-b516-c52cd28f6025"),
            listOf("k", "podcast:guid"),
            listOf("r", "https://www.boostmebitch.com/?podcast=14161bc7-6290-4ecf-b516-c52cd28f6025"),
            listOf("imeta", "url https://www.boostmebitch.com/api/og/boost.png?sats=333", "m image/png", "dim 1200x300"),
            listOf("amount", "333000"), listOf("client", "BoostMeBitch"), listOf("t", "boostagram"), listOf("t", "value4value"),
        )
        val content = """
            ⚡ Boost ⚡

            boostmebitch.com user boosted 333 sats to RevDoc Presents: 1996 Buick Roadmaster, Gold by Reverend Doctor Phifer via BoostMeBitch

            www.boostmebitch.com/?album=14161bc7-6290-4ecf-b516-c52cd28f6025

            https://www.boostmebitch.com/api/og/boost.png?sats=333
        """.trimIndent()
        val boost = BoostNote.find(tags, content)!!
        assertEquals("14161bc7-6290-4ecf-b516-c52cd28f6025", boost.showGuid)
        assertNull(boost.itemGuid)
        assertTrue(boost.showOnly)
        assertEquals("RevDoc Presents: 1996 Buick Roadmaster, Gold by Reverend Doctor Phifer", boost.label)
        assertEquals("https://www.boostmebitch.com/?podcast=14161bc7-6290-4ecf-b516-c52cd28f6025", boost.pageUrl)
        val tracks = listOf(ep("Track 1", "t1"), ep("Track 2", "t2"))
        assertEquals("a show-only boost plays the first item", "t1", boost.item(tracks)?.guid)
        assertFalse(boost.matches(tracks[1]))
    }

    /** Fountain: item first, `k` before `i`, no amount, no `t`; the receipt is quoted in the text only. */
    @Test fun fountainItemFirstNote() {
        val tags = listOf(
            listOf("k", "podcast:item:guid"), listOf("i", "podcast:item:guid:ITEM-1", "https://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D"),
            listOf("k", "podcast:guid"), listOf("i", "podcast:guid:SHOW-1", "https://fountain.fm/show/51hgGerqfMRRaqT5npXx"),
        )
        val content = "V4V\n\nhttps://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D\n\nnostr:nevent1qvzqqqpxqupz"
        val boost = BoostNote.find(tags, content)!!
        assertEquals("SHOW-1", boost.showGuid)
        assertEquals("ITEM-1", boost.itemGuid)
        assertEquals("the item's hint before the show's", "https://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D", boost.pageUrl)
        assertTrue(boost.owns("https://fountain.fm/episode/1zJJ5FN3A9afzTezYx1D"))
        assertNull(boost.label)
        assertFalse(boost.showOnly)
        assertNull("no sign of payment at all", BoostNote.parse(tags, "V4V"))
    }

    /** The spec's order with a song and playlist after the boosted pair, and MSP 2.0's publisher tag: the first pair wins. */
    @Test fun firstPairWinsAndPublisherIsSkipped() {
        val tags = listOf(
            listOf("i", "podcast:publisher:guid:PUB"), listOf("k", "podcast:publisher:guid"),
            listOf("i", "podcast:guid:EPISODE-SHOW"), listOf("k", "podcast:guid"),
            listOf("i", "podcast:item:guid:EPISODE"), listOf("k", "podcast:item:guid"),
            listOf("i", "podcast:guid:SONG-FEED"), listOf("i", "podcast:item:guid:SONG"),
            listOf("i", "podcast:guid:PLAYLIST"),
            listOf("amount", "100000"),
        )
        val content = "⚡ Boost ⚡\n\nReed boosted 100 sats → Various & Assorted\n📻 Slept Til Tuesday (Demo)"
        val boost = BoostNote.find(tags, content)!!
        assertEquals("EPISODE-SHOW", boost.showGuid)
        assertEquals("EPISODE", boost.itemGuid)
        assertEquals("Various & Assorted", boost.label)
        assertNull(boost.pageUrl)
    }

    @Test fun sentenceTarget() {
        assertEquals(
            "Sing For You by The Doerfels",
            BoostNote.sentenceTarget("rev.hodl boosted 121 sats to Sing For You by The Doerfels from ITDV music playlist via BoostMeBitch"),
        )
        assertEquals("Show", BoostNote.sentenceTarget("Alice boosted 1 sat to Show"))
        assertNull(BoostNote.sentenceTarget("⚡Just boosted 420 sats 📱 via OnlyBoosts Radio"))
    }

    @Test fun podcastIndexCredentialsAndHeaders() {
        assertNull(PodcastIndexApi.Credentials.of("", "s"))
        assertNull("an unset build setting", PodcastIndexApi.Credentials.of("$(PODCAST_INDEX_KEY)", "$(PODCAST_INDEX_SECRET)"))
        assertNull(PodcastIndexApi.Credentials.of("REPLACE_ME", "REPLACE_ME"))
        val c = PodcastIndexApi.Credentials.of("KEY", "SECRET")
        assertNotNull(c)
        val h = PodcastIndexApi.headers(c!!, 1_700_000_000, "NostrVault/3.5")
        assertEquals("KEY", h["X-Auth-Key"])
        assertEquals("1700000000", h["X-Auth-Date"])
        assertEquals("NostrVault/3.5", h["User-Agent"])
        // printf 'KEYSECRET1700000000' | shasum -a 1
        assertEquals("5f8983664e541a83aaae7f3a47f1957fbca48aec", h["Authorization"])
    }

    @Test fun podcastIndexByGuid() {
        assertEquals(
            "https://api.podcastindex.org/api/1.0/podcasts/byguid?guid=14161bc7-6290-4ecf-b516-c52cd28f6025",
            PodcastIndexApi.byGuidUrl("14161bc7-6290-4ecf-b516-c52cd28f6025"),
        )
        assertNull("only GUID characters go in the URL", PodcastIndexApi.byGuidUrl("a&b=c"))
        assertNull(PodcastIndexApi.byGuidUrl(""))
        val reply = """
            {"status":"true","feed":{"id":1,"podcastGuid":"14161BC7-6290-4ecf-b516-c52cd28f6025",
             "url":"https://feeds.example/album.xml","title":"RevDoc Presents",
             "artwork":"https://img.example/a.jpg","image":"http://img.example/b.jpg"}}
        """.trimIndent()
        val show = PodcastIndexApi.show(reply, "14161bc7-6290-4ecf-b516-c52cd28f6025")
        assertEquals("https://feeds.example/album.xml", show?.feedUrl)
        assertEquals("https://img.example/a.jpg", show?.artworkUrl)
        assertEquals("RevDoc Presents", show?.title)
        assertNull("filed under another GUID", PodcastIndexApi.show(reply, "another-guid"))
        assertNull("https feeds only", PodcastIndexApi.show("""{"feed":{"podcastGuid":"g","url":"http://feeds.example/x.xml"}}""", "g"))
        assertNull("no match", PodcastIndexApi.show("""{"status":"true","feed":[]}""", "g"))
    }
}
