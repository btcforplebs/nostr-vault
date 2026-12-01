package com.nostrvault.data.podcast

import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twin of MediaLogicTests/PodcastFeedTests.swift. */
class PodcastFeedTest {
    /** A valid npub, built here so the checksum is real. */
    private val npub = HavenBridge.encodeNpub("07".repeat(32))!!

    private fun feed(channel: String, items: String = "", itunesPrefix: String = "itunes") = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:$itunesPrefix="http://www.itunes.com/dtds/podcast-1.0.dtd"
             xmlns:podcast="https://podcastindex.org/namespace/1.0"
             xmlns:content="http://purl.org/rss/1.0/modules/content/"
             xmlns:atom="http://www.w3.org/2005/Atom">
        <channel>
        $channel
        $items
        </channel>
        </rss>
    """.trimIndent()

    private fun parse(xml: String, feedUrl: String? = null) = PodcastFeedParser.parse(xml.toByteArray(), feedUrl)

    @Test
    fun readsShowAndEpisodes() {
        val xml = feed(
            channel = """
            <title>Bitcoin &amp; Friends</title>
            <link>https://show.example</link>
            <atom:link href="https://feeds.example/rss" rel="self"/>
            <description><![CDATA[A <b>weekly</b> show.]]></description>
            <language>en</language>
            <itunes:author>Host Name</itunes:author>
            <image><url>https://img.example/rss.jpg</url></image>
            <itunes:image href="https://img.example/itunes.jpg"/>
            <podcast:guid>917393e3-1b1e-5cef-ace4-edaa54e1f810</podcast:guid>
            <podcast:medium>Podcast</podcast:medium>
            <podcast:license>cc-by-4.0</podcast:license>
            <podcast:value type="lightning" method="keysend">
              <podcast:valueRecipient name="Host" type="node" address="02abc" split="90"/>
              <podcast:valueRecipient name="App" type="lnaddress" address="a@b.c" split="10" fee="true"/>
            </podcast:value>
            """,
            items = """
            <item>
              <title>Episode 2</title>
              <guid isPermaLink="false">https://show.example/ep/2/</guid>
              <pubDate>Tue, 17 Nov 2026 10:00:00 +0000</pubDate>
              <enclosure url="https://media.example/2.mp3" type="audio/mpeg" length="48000000"/>
              <itunes:duration>1:02:03</itunes:duration>
              <itunes:season>3</itunes:season>
              <itunes:episode>2</itunes:episode>
              <itunes:image href="https://img.example/2.jpg"/>
              <podcast:chapters url="https://show.example/2.json" type="application/json+chapters"/>
              <podcast:transcript url="https://show.example/2.vtt" type="text/vtt"/>
              <podcast:value type="lightning"><podcast:valueRecipient type="node" address="item" split="1"/></podcast:value>
              <itunes:summary>Summary only</itunes:summary>
            </item>
            <item>
              <title>Episode 1</title>
              <guid>ep-1</guid>
              <pubDate>Mon, 9 Nov 2026 10:00:00 GMT</pubDate>
              <enclosure url="https://media.example/1.mp3" type="audio/mpeg" length="0"/>
              <itunes:duration>3600</itunes:duration>
              <description>Plain description</description>
            </item>
            """,
        )
        val f = parse(xml, "https://feeds.example/rss")!!
        assertEquals("Bitcoin & Friends", f.title)
        assertEquals("https://show.example", f.link)
        assertEquals("A <b>weekly</b> show.", f.summary)
        assertEquals("Host Name", f.author)
        assertEquals("en", f.language)
        assertEquals("itunes:image wins over <image><url>", "https://img.example/itunes.jpg", f.imageUrl)
        assertEquals("podcast", f.medium)
        assertEquals("cc-by-4.0", f.license)
        assertEquals(PodcastId.Show("917393e3-1b1e-5cef-ace4-edaa54e1f810"), f.id)
        assertFalse(f.isBlocked)
        assertEquals("item-level value is not the show's", listOf("02abc", "a@b.c"), f.valueRecipients.map { it.address })
        assertEquals(true, f.valueRecipients.last().isFee)
        assertEquals(90, f.valueRecipients.first().split)

        assertEquals(2, f.episodes.size)
        val e2 = f.episodes[0]
        assertEquals("Episode 2", e2.title)
        assertEquals(PodcastId.Episode("https://show.example/ep/2/"), e2.podcastId)
        assertEquals("https://media.example/2.mp3", e2.audioUrl)
        assertEquals("audio/mpeg", e2.enclosureType)
        assertEquals(48_000_000L, e2.enclosureLength)
        assertEquals(3723, e2.duration)
        assertEquals(3, e2.season)
        assertEquals(2, e2.episodeNumber)
        assertEquals("https://img.example/2.jpg", e2.imageUrl)
        assertEquals("https://show.example/2.json", e2.chaptersUrl)
        assertEquals("https://show.example/2.vtt", e2.transcriptUrl)
        assertEquals("Summary only", e2.summary)
        assertEquals(1_794_909_600L, e2.published)

        val e1 = f.episodes[1]
        assertNull("length 0 means unknown", e1.enclosureLength)
        assertEquals(3600, e1.duration)
        assertEquals("Plain description", e1.summary)
        assertNotNull("GMT and a one-digit day still parse", e1.published)
        assertEquals(listOf("Episode 2", "Episode 1"), f.playableEpisodes.map { it.title })
    }

    @Test
    fun derivesGuidFromFeedUrlWhenFeedHasNone() {
        val f = parse(feed("<title>X</title>"), "https://podnews.net/rss")!!
        assertNull(f.declaredGuid)
        assertEquals("9b024349-ccf0-5f69-a609-6b82873eab3c", f.guid)
        assertNull(parse(feed("<title>X</title>"))!!.id)
    }

    @Test
    fun itunesBlockBlocksShow() {
        assertTrue(parse(feed("<title>X</title><itunes:block>Yes</itunes:block>"))!!.isBlocked)
    }

    @Test
    fun unboundedPodcastBlockBlocksButSluggedOneDoesNot() {
        assertTrue(parse(feed("<title>X</title><podcast:block>yes</podcast:block>"))!!.isBlocked)
        val others = parse(feed("""
            <title>X</title><podcast:block id="google">yes</podcast:block><podcast:block id="amazon">yes</podcast:block>
        """))!!
        assertFalse(others.isBlocked)
        assertFalse(parse(feed("<title>X</title><podcast:block>no</podcast:block>"))!!.isBlocked)
    }

    @Test
    fun blockedOrSilentEpisodesAreNotPlayable() {
        val f = parse(feed("<title>X</title>", """
            <item><title>Blocked</title><guid>b</guid><enclosure url="https://m/b.mp3"/><itunes:block>yes</itunes:block></item>
            <item><title>No audio</title><guid>n</guid></item>
            <item><title>FTP</title><guid>f</guid><enclosure url="ftp://m/f.mp3"/></item>
            <item><title>No guid</title><enclosure url="https://m/g.mp3"/></item>
        """))!!
        assertEquals(4, f.episodes.size)
        assertEquals(listOf("No guid"), f.playableEpisodes.map { it.title })
        assertNull("no <guid>: playable, but nothing to comment on", f.playableEpisodes[0].podcastId)
    }

    @Test
    fun oddItunesPrefixStillReads() {
        val f = parse(feed("<title>X</title><it:author>Odd</it:author><it:block>yes</it:block>", itunesPrefix = "it"))!!
        assertEquals("Odd", f.author)
        assertTrue(f.isBlocked)
    }

    @Test
    fun npubLinkOrder() {
        val other = HavenBridge.encodeNpub("09".repeat(32))!!
        val social = parse(feed("""
            <title>X</title>
            <description>find me at $other</description>
            <podcast:socialInteract protocol="nostr" accountId="$npub" uri="nostr:$npub"/>
        """))!!
        assertEquals("socialInteract beats the description", npub, social.linkedNpub)

        val person = parse(feed("""
            <title>X</title>
            <podcast:person href="https://example.com/$other">Not nostr</podcast:person>
            <podcast:person href="https://njump.me/$npub">Host</podcast:person>
        """))!!
        assertEquals("only nostr:/njump hrefs count", npub, person.linkedNpub)

        val owner = parse(feed("""
            <title>X</title><itunes:owner><itunes:name>Host ${npub.uppercase()}</itunes:name></itunes:owner>
        """))!!
        assertEquals(npub, owner.linkedNpub)
    }

    @Test
    fun badChecksumNpubIsIgnored() {
        val broken = npub.dropLast(1) + (if (npub.endsWith("q")) "p" else "q")
        assertNull(PodcastNostrLink.first("x $broken y"))
        assertEquals(npub, PodcastNostrLink.first("x $npub y"))
    }

    @Test
    fun rejectsNonFeedsAndOversizeData() {
        assertNull(PodcastFeedParser.parse("not xml".toByteArray()))
        assertNull(PodcastFeedParser.parse("<html><body/></html>".toByteArray()))
        assertNull(PodcastFeedParser.parse(ByteArray(PodcastFeedParser.MAX_FEED_BYTES + 1)))
    }

    @Test
    fun durationAndDateShapes() {
        assertEquals(3723, PodcastFeedParser.seconds("62:03"))
        assertEquals(3600, PodcastFeedParser.seconds("3600.7"))
        assertNull(PodcastFeedParser.seconds("1:2:3:4"))
        assertNull(PodcastFeedParser.seconds("abc"))
        assertNotNull(PodcastFeedParser.date("Tue, 17 Nov 2026 10:00:00 EST"))
        assertNotNull(PodcastFeedParser.date("17 Nov 2026 10:00:00 +0100"))
        assertNotNull(PodcastFeedParser.date("2026-11-17T10:00:00Z"))
        assertNull(PodcastFeedParser.date("yesterday"))
        // A wrong weekday (17 Nov 2026 is a Tuesday) still parses: feeds get it wrong.
        assertEquals(1_794_909_600L, PodcastFeedParser.date("Fri, 17 Nov 2026 10:00:00 +0000"))
    }

    @Test
    fun externalEntitiesAreNotResolved() {
        val xml = """
            <?xml version="1.0"?>
            <!DOCTYPE rss [<!ENTITY x SYSTEM "file:///etc/hosts">]>
            <rss version="2.0"><channel><title>T&x;</title></channel></rss>
        """.trimIndent()
        val f = PodcastFeedParser.parse(xml.toByteArray())
        assertFalse(f?.title?.contains("localhost") ?: false)
    }
}
