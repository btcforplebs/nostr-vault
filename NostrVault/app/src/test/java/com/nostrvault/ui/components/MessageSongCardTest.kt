package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MessageLinks
import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which message cards have a play button, and what it plays. */
class MessageSongCardTest {
    private val author = "a1".repeat(32)
    private fun ref(kind: Int) = MessageLinks.ref(HavenBridge.encodeNaddr("a", author, kind)!!)!!
    private fun note(kind: Int, vararg tags: List<String>) =
        FeedNote.fromEvent("cd".repeat(32), author, "", listOf(listOf("d", "a")) + tags, 10, kind, verify = { false })

    private val song = note(36787, listOf("title", "A song"), listOf("url", "https://a.example/a.mp3"), listOf("image", "https://a.example/a.jpg"))
    private val episode = note(30054, listOf("title", "One"), listOf("audio", "https://a.example/1.mp3"), listOf("image", "https://a.example/a.jpg"))

    @Test fun aLinkedSongOrPodcastHasAPlayButton() {
        assertTrue(MessageCardText.plays(ref(36787), null))
        assertTrue(MessageCardText.plays(ref(30054), null))
        assertFalse(MessageCardText.plays(ref(30023), null))
    }

    @Test fun oneThatIsHereNeedsSomethingToPlay() {
        assertTrue(MessageCardText.plays(ref(36787), song))
        assertTrue(MessageCardText.plays(ref(30054), episode))
        assertFalse("no audio", MessageCardText.plays(ref(30054), note(30054, listOf("title", "One"))))
        assertFalse(MessageCardText.plays(ref(1), note(1)))
    }

    @Test fun anEpisodePlaysUnderItsShowsName() {
        val played = MessageEpisode.of(episode, "The show")!!
        assertEquals(listOf("https://a.example/1.mp3", "One", "The show"), listOf(played.audioUrl, played.title, played.showTitle))
        assertEquals(played.playerId, MessageCardText.playerId(episode))
        assertNull(MessageEpisode.of(note(30054, listOf("audio", "file:///x.mp3")), null))
    }

    @Test fun onlyAWantedSongThatIsShownStartsAfterLoading() {
        assertTrue(MessageCardText.startsNow(wanted = true, song, hidden = null))
        assertTrue(MessageCardText.startsNow(wanted = true, episode, hidden = null))
        assertFalse("blocked or muted", MessageCardText.startsNow(wanted = true, song, hidden = "Quote from someone you blocked"))
        assertFalse("not tapped", MessageCardText.startsNow(wanted = false, song, hidden = null))
        assertFalse("not here", MessageCardText.startsNow(wanted = true, null, hidden = null))
        assertFalse("nothing to play", MessageCardText.startsNow(wanted = true, note(1), hidden = null))
        val card = java.io.File("src/main/java/com/nostrvault/ui/components/MessageCard.kt").readText()
        assertTrue("MessageCardText.startsNow(playWhenHere, note, hidden)" in card)
    }

    @Test fun neitherLoadsItsCover() {
        assertNull(MessageCardText.picture(song))
        assertNull(MessageCardText.picture(episode))
    }
}
