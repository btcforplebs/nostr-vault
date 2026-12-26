package com.nostrvault.data.audio

import com.nostrvault.data.podcast.PodcastId
import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Audio plan B8: zaps name the song (`a`) or podcast item (NIP-73 `i`/`k`). Pure tag rules only: nothing here signs,
 * posts or pays. iOS: AudioZapItemTests.swift, the same cases.
 */
class AudioZapItemTest {
    private val artist = "a".repeat(64)
    private val address = "36787:$artist:song-1"
    private val episodeGuid = "https://show.example/ep/1/"

    private fun build(noteId: String = "", addressTag: String? = null, item: AudioZapItem? = null, lnurl: String = "artist@example.com") =
        ZapRequestTags.build(artist, listOf("wss://r.example"), 21_000, noteId, addressTag, "wss://stream.example", item?.tags.orEmpty(), lnurl)

    @Test
    fun trackZapAddsATag() {
        val item = AudioZapItem(AudioCommentTarget.track(address))
        assertEquals(listOf(listOf("a", address)), item.tags)
        assertEquals(listOf(
            listOf("p", artist), listOf("relays", "wss://r.example"), listOf("amount", "21000"),
            listOf("a", address), listOf("lnurl", "artist@example.com"),
        ), build(item = item))
    }

    @Test
    fun episodeZapAddsNip73IAndK() {
        val item = AudioZapItem(AudioCommentTarget.Podcast(PodcastId.Episode(episodeGuid), "https://show.example/ep/1"))
        val tags = build(item = item)
        assertTrue(listOf("i", "podcast:item:guid:$episodeGuid", "https://show.example/ep/1") in tags)
        assertTrue(listOf("k", "podcast:item:guid") in tags)
        assertFalse(tags.any { it.first() == "a" || it.first() == "e" })
        assertEquals(listOf("lnurl", "artist@example.com"), tags.last())
    }

    @Test
    fun showZapUsesShowId() {
        val item = AudioZapItem(AudioCommentTarget.Podcast(PodcastId.Show("feed-guid"), null))
        assertEquals(listOf(listOf("i", "podcast:guid:feed-guid"), listOf("k", "podcast:guid")), item.tags)
    }

    @Test
    fun commentZapNamesCommentAndItem() {
        val item = AudioZapItem(AudioCommentTarget.Podcast(PodcastId.Episode(episodeGuid), null), "c0ffee")
        val tags = build(noteId = item.commentId.orEmpty(), item = item)
        assertEquals(listOf("e", "c0ffee"), tags[3])
        assertTrue(listOf("i", "podcast:item:guid:$episodeGuid") in tags)
        // The comment, not the episode, is what a second tap repeats.
        assertNull(item.pendingItem)
        assertEquals("c0ffee", ZapRequestTags.pendingKey("c0ffee", item.pendingItem, artist))
    }

    @Test
    fun wavlakeSongZapHasNoItemTags() {
        assertEquals(emptyList<List<String>>(), AudioZapItem().tags)
        assertEquals(build(), build(item = AudioZapItem()))
    }

    /** Routing ZapSendService through ZapRequestTags keeps every existing caller's request byte for byte. */
    @Test
    fun existingZapShapesUnchanged() {
        assertEquals(listOf(
            listOf("p", artist), listOf("relays", "wss://r.example"), listOf("amount", "21000"), listOf("e", "n1"), listOf("lnurl", "LNURL1ABC"),
        ), build(noteId = "n1", lnurl = "lnurl:LNURL1ABC"))
        assertEquals(listOf(
            listOf("p", artist), listOf("relays", "wss://r.example"), listOf("amount", "21000"),
            listOf("a", "30311:$artist:live", "wss://stream.example"), listOf("lnurl", "artist@example.com"),
        ), build(addressTag = "30311:$artist:live"))
        // No lnurl: no tag, as before.
        assertFalse(build(lnurl = "").any { it.first() == "lnurl" })
    }

    @Test
    fun itemATagNeverDoublesStreamA() {
        val tags = build(addressTag = address, item = AudioZapItem(AudioCommentTarget.Track(address)))
        assertEquals(1, tags.count { it.first() == "a" })
    }

    @Test
    fun pendingKeysDifferPerItem() {
        val a = AudioZapItem(AudioCommentTarget.Podcast(PodcastId.Episode("one"), null)).pendingItem
        val b = AudioZapItem(AudioCommentTarget.Podcast(PodcastId.Episode("two"), null)).pendingItem
        assertNotEquals(ZapRequestTags.pendingKey("", a, artist), ZapRequestTags.pendingKey("", b, artist))
        assertEquals("p:$artist", ZapRequestTags.pendingKey("", AudioZapItem().pendingItem, artist))
        // Today's keys are unchanged.
        assertEquals(com.nostrvault.service.PendingZaps.key("n1", artist), ZapRequestTags.pendingKey("n1", null, artist))
        assertEquals(com.nostrvault.service.PendingZaps.key("", artist), ZapRequestTags.pendingKey("", null, artist))
    }

    /** A split song zaps everyone at once: each is claimed on its own, and the same person twice still asks. */
    @Test
    fun peopleASongIsSplitBetweenAreNotRepeatsOfEachOther() {
        val song = AudioZapItem(AudioCommentTarget.track(address)).pendingItem
        val pending = com.nostrvault.service.PendingZaps { 0L }
        val drummer = "b".repeat(64)
        assertTrue(pending.claim(ZapRequestTags.pendingKey("", song, artist)) != null)
        assertTrue("the second payee was refused", pending.claim(ZapRequestTags.pendingKey("", song, drummer)) != null)
        assertNull("a second tap still asks", pending.claim(ZapRequestTags.pendingKey("", song, artist)))
    }

    @Test
    fun podcasterHexFromFeedNpub() {
        val npub = HavenBridge.encodeNpub(artist)!!
        assertEquals(artist, AudioZapRecipient.podcasterHex(npub))
        val broken = npub.dropLast(1) + (if (npub.last() == 'q') "p" else "q")
        assertNull(AudioZapRecipient.podcasterHex(broken))
        assertNull(AudioZapRecipient.podcasterHex(null))
    }
}
