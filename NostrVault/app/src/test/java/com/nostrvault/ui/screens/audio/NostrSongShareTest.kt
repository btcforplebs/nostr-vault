package com.nostrvault.ui.screens.audio

import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** Sharing a Nostr song (Music tab check 2026-12-07): its naddr, the note "Post about this" starts, and its q tags. */
class NostrSongShareTest {
    private val artist = "c3".repeat(32)

    @Test fun naddrIsOnlyForASongAddress() {
        assertEquals(HavenBridge.encodeNaddr("abc", artist, 36787), NostrSongShare.naddr("36787:$artist:abc"))
        assertNotNull(NostrSongShare.naddr("31337:$artist:abc"))
        assertNull("an article is not a song", NostrSongShare.naddr("30023:$artist:abc"))
        assertNull(NostrSongShare.naddr("36787:short:abc"))
        assertNull(NostrSongShare.naddr("36787:$artist:"))
    }

    @Test fun theNoteIsTitleArtistAndTheSong() {
        assertEquals("untitled by 猫 シ Corp.\n\nnostr:naddr1x", NostrSongShare.noteText(" untitled ", " 猫 シ Corp.", "naddr1x"))
        assertEquals("A song", NostrSongShare.noteText(" ", null, null))
    }

    @Test fun aSongNaddrGetsOneQAndItsAuthorsP() {
        val song = HavenBridge.encodeNaddr("abc", artist, 36787)!!
        val live = HavenBridge.encodeNaddr("lot", artist, 30311)!!
        assertEquals(
            listOf(listOf("q", "36787:$artist:abc", ""), listOf("p", artist)),
            NostrSongShare.quoteTags("hi nostr:$song nostr:$song nostr:$live"),
        )
        assertEquals(emptyList<List<String>>(), NostrSongShare.quoteTags("no quotes"))
    }

    @Test fun aQuotedSongEventIsASongCardNotText() {
        val tags = listOf(listOf("d", "abc"), listOf("title", "untitled"), listOf("url", "https://x.example/a.mp3"))
        val song = com.nostrvault.data.model.FeedNote.fromEvent("e1", artist, "Hidden track b9", tags, 1L, 36787) { true }
        assertEquals("untitled", nostrSongOf(song)?.title)
        val note = com.nostrvault.data.model.FeedNote.fromEvent("e2", artist, "hello", emptyList(), 1L, 1) { true }
        assertNull(nostrSongOf(note))
    }
}
