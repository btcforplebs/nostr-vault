package com.nostrvault.data.podcast

import com.nostrvault.data.podcast.PodcastSubscriptionList.Change
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twin of MediaLogicTests/PodcastSubscriptionTests.swift. */
class PodcastSubscriptionTest {
    private val show = "ab".repeat(32)
    private fun feed(url: String) = PodcastSubscription.Feed(url)

    // ---- Items

    @Test
    fun readsUrlAndPItemsAndKeepsOtherTags() {
        val tags = listOf(
            listOf("url", "https://feeds.example.com/a.xml"), listOf("p", show.uppercase()),
            listOf("alt", "Favorite podcasts"), listOf("p", "nothex"), listOf("url", "mailto:x"),
        )
        val list = PodcastSubscriptionList.read(tags, null)
        assertEquals(listOf(feed("https://feeds.example.com/a.xml"), PodcastSubscription.Show(show)), list.publicItems)
        assertEquals(listOf(listOf("alt", "Favorite podcasts"), listOf("p", "nothex"), listOf("url", "mailto:x")), list.otherPublicTags)
        assertTrue(list.privateItems.isEmpty())
    }

    @Test
    fun sameFeedSpelledTwiceIsOneItem() {
        val list = PodcastSubscriptionList.read(
            listOf(listOf("url", "https://Feeds.Example.com/a.xml/")),
            listOf(listOf("url", "https://feeds.example.com/a.xml")),
        )
        assertEquals(1, list.all.size)
        assertTrue(list.contains(feed("HTTPS://feeds.example.com/a.xml")))
        // The path is the publisher's: its case still matters.
        assertFalse(list.contains(feed("https://feeds.example.com/A.xml")))
    }

    @Test
    fun feedUrlAcceptsPodcastAppSchemes() {
        assertEquals("https://x.com/rss", PodcastSubscription.feedUrl(" feed://x.com/rss "))
        assertEquals("https://x.com/rss", PodcastSubscription.feedUrl("feed:https://x.com/rss"))
        assertEquals("https://x.com/rss", PodcastSubscription.feedUrl("itpc://x.com/rss"))
        assertNull(PodcastSubscription.feedUrl("not a link"))
        assertNull(PodcastSubscription.feedUrl("javascript:alert(1)"))
    }

    // ---- Private part

    @Test
    fun privateTagsParse() {
        assertNull("a signer that didn't answer, not an empty list", PodcastSubscriptionList.privateTags(""))
        assertNull(PodcastSubscriptionList.privateTags(" \n"))
        assertEquals(emptyList<List<String>>(), PodcastSubscriptionList.privateTags("[]"))
        assertEquals(listOf(listOf("url", "https://a.com/f")), PodcastSubscriptionList.privateTags("""[["url","https://a.com/f"]]"""))
        // Not a tag array: unreadable, so a write never replaces it.
        assertNull(PodcastSubscriptionList.privateTags("hello"))
        assertNull(PodcastSubscriptionList.privateTags("""{"url":"x"}"""))
        assertNull(PodcastSubscriptionList.privateTags("""[["url",3]]"""))
    }

    @Test
    fun privatePlaintextRoundTrips() {
        val list = PodcastSubscriptionList(otherPrivateTags = listOf(listOf("t", "keep"))).add(feed("https://a.com/f"), shared = false)
        val text = list.privatePlaintext!!
        assertEquals(list, PodcastSubscriptionList.read(emptyList(), PodcastSubscriptionList.privateTags(text)))
        assertNull(PodcastSubscriptionList().privatePlaintext)
    }

    // ---- Share my shows

    @Test
    fun newListIsPrivateByDefault() {
        val edit = PodcastSubscriptionList.edit(emptyList(), emptyList(), Change.Add(feed("https://a.com/f")), shareWhenEmpty = false)
        assertEquals(emptyList<List<String>>(), edit.list.publicTags)
        assertEquals(listOf(feed("https://a.com/f")), edit.list.privateItems)
        assertFalse(edit.shared)
        assertFalse(edit.keepContent)
    }

    @Test
    fun emptyListFollowsDeviceChoice() {
        val edit = PodcastSubscriptionList.edit(emptyList(), emptyList(), Change.Add(PodcastSubscription.Show(show)), shareWhenEmpty = true)
        assertEquals(listOf(listOf("p", show)), edit.list.publicTags)
        assertTrue(edit.keepContent)
    }

    @Test
    fun aPublicListFromAnotherAppReadsAsShared() {
        val tags = listOf(listOf("url", "https://a.com/f"))
        assertTrue(PodcastSubscriptionList.read(tags, emptyList()).isShared(whenEmpty = false))
        // A new show joins the side the switch shows.
        val edit = PodcastSubscriptionList.edit(tags, emptyList(), Change.Add(feed("https://b.com/f")), shareWhenEmpty = false)
        assertEquals(2, edit.list.publicItems.size)
    }

    @Test
    fun sharingMovesEverythingAndBack() {
        val tags = listOf(listOf("alt", "x"), listOf("url", "https://a.com/f"))
        val priv = listOf(listOf("url", "https://b.com/f"), listOf("t", "secret"))
        val off = PodcastSubscriptionList.edit(tags, priv, Change.Share(false), shareWhenEmpty = false)
        assertEquals(listOf(listOf("alt", "x")), off.list.publicTags)
        assertEquals(listOf(feed("https://a.com/f"), feed("https://b.com/f")), off.list.privateItems)
        assertEquals("unknown private tags stay private", listOf(listOf("t", "secret")), off.list.otherPrivateTags)
        assertFalse(off.shared)

        val on = PodcastSubscriptionList.edit(off.list.publicTags, off.list.privateTagList, Change.Share(true), shareWhenEmpty = false)
        assertEquals(listOf(listOf("alt", "x"), listOf("url", "https://a.com/f"), listOf("url", "https://b.com/f")), on.list.publicTags)
        assertEquals(listOf(listOf("t", "secret")), on.list.privateTagList)
        assertTrue(on.shared)
    }

    @Test
    fun removeFromEitherSideAndKeepContentWhenPrivateUnchanged() {
        val tags = listOf(listOf("url", "https://a.com/f"))
        val priv = listOf(listOf("p", show))
        val removePublic = PodcastSubscriptionList.edit(tags, priv, Change.Remove(feed("https://a.com/f/")), shareWhenEmpty = false)
        assertEquals(emptyList<List<String>>(), removePublic.list.publicTags)
        assertTrue("private part untouched: the old ciphertext goes back", removePublic.keepContent)

        val removePrivate = PodcastSubscriptionList.edit(tags, priv, Change.Remove(PodcastSubscription.Show(show)), shareWhenEmpty = false)
        assertTrue(removePrivate.list.privateItems.isEmpty())
        assertFalse(removePrivate.keepContent)
        assertNull(removePrivate.list.privatePlaintext)
    }

    @Test
    fun addingWhatIsThereChangesNothing() {
        val edit = PodcastSubscriptionList.edit(emptyList(), listOf(listOf("url", "https://a.com/f")), Change.Add(feed("https://A.com/f")), shareWhenEmpty = true)
        assertTrue(edit.keepContent)
        assertEquals(emptyList<List<String>>(), edit.list.publicTags)
    }

    // ---- Episodes

    @Test
    fun rssEpisodeRef() {
        val ep = PodcastEpisode(title = "One", guid = "g-1", enclosureUrl = "https://a.com/1.mp3", summary = "<p>Hi &amp;lt;there&amp;gt;</p><p>Two</p>")
        val feed = PodcastFeed(title = "Show", imageUrl = "https://a.com/cover.jpg", episodes = listOf(ep))
        val ref = PodcastEpisodeRef.of(ep, feed, "https://a.com/rss")!!
        assertEquals("g-1", ref.playKey)
        assertEquals("podcast:g-1", ref.playerId)
        assertEquals("https://a.com/cover.jpg", ref.artworkUrl)
        assertEquals("Hi &lt;there&gt;\nTwo", ref.summary)
        assertEquals(PodcastId.Episode("g-1"), ref.podcastId)
        assertEquals(PodcastShowRef.Feed("https://a.com/rss"), ref.show)

        assertEquals("https://a.com/1.mp3", PodcastEpisodeRef.of(ep.copy(guid = null), feed, "x")?.playKey)
        assertNull(PodcastEpisodeRef.of(ep.copy(isBlocked = true), feed, "x"))
    }

    @Test
    fun nostrShowBuilderAndEpisodeRef() {
        fun ev(id: String, kind: Int, at: Long, tags: List<List<String>>, by: String = show) = PodcastDiscoveryEvent(id, by, at, kind, tags, "")
        val events = listOf(
            ev("m1", 10154, 10, listOf(listOf("title", "Old"))),
            ev("m2", 10154, 20, listOf(listOf("title", "Nostr Show"), listOf("image", "https://b.com/i.png"))),
            ev("e1", 54, 30, listOf(listOf("title", "Ep 1"), listOf("audio", "https://b.com/1.mp3"), listOf("i", "podcast:item:guid:shared-guid"))),
            ev("p1", 30054, 40, listOf(listOf("d", "x"), listOf("title", "Old cut"), listOf("audio", "https://b.com/old.mp3"))),
            ev("p2", 30054, 50, listOf(listOf("d", "x"), listOf("title", "New cut"), listOf("audio", "https://b.com/new.mp3"))),
            ev("z", 54, 60, listOf(listOf("title", "Not theirs"), listOf("audio", "https://c.com/z.mp3")), by = "cd".repeat(32)),
        )
        val s = PodcastNostrShowBuilder.show(show, events)
        assertEquals("Nostr Show", s.title)
        assertEquals(listOf("New cut", "Ep 1"), s.episodes.map { it.title })

        val ref1 = PodcastEpisodeRef.of(s.episodes[1], s)!!
        assertEquals("an RSS twin with the same guid resumes in the same place", "shared-guid", ref1.playKey)
        assertEquals("https://b.com/i.png", ref1.artworkUrl)
        assertEquals("nostr:p2", PodcastEpisodeRef.of(s.episodes[0], s)!!.playKey)
    }

    @Test
    fun playerTrackIsAnEpisode() {
        val ref = PodcastEpisodeRef(playKey = "g", title = "T", showTitle = "S", show = PodcastShowRef.Feed("https://a/rss"), audioUrl = "https://a/1.mp3", duration = 60)
        val track = PodcastPlayback.track(ref)
        assertEquals("podcast:g", track.id)
        assertEquals(com.nostrvault.service.audio.AudioSource.Episode("g"), track.source)
        assertTrue("back 15 / forward 30 and speed come from the player", track.skipsBySeconds && track.allowsSpeed)
    }
}
