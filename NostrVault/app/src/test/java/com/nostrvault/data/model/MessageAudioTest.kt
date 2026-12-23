package com.nostrvault.data.model

import com.nostrvault.ui.components.MessageAudio
import com.nostrvault.ui.components.MessageMentions
import org.junit.Assert.assertEquals
import org.junit.Test

/** An audio file linked in a message: a row with a play button, and "Audio" where there is only a line. */
class MessageAudioTest {
    private fun audio(text: String) =
        MessageLinks.parse(text).items.filterIsInstance<MessageLinks.Token.Audio>().map { it.url }

    @Test fun aLineSaysWhatItIs() {
        assertEquals("Audio", MessageLine.of("https://a.example/song.mp3"))
        assertEquals("Listen: Audio", MessageLine.of("Listen: https://a.example/song.M4A?x=1"))
    }

    @Test fun everyAudioTypeIsARow() {
        for (type in listOf("mp3", "m4a", "ogg", "wav", "flac", "MP3")) {
            val url = "https://a.example/b/c.$type"
            assertEquals(listOf(url), audio("Hear $url."))
            assertEquals(listOf("$url?a=1#t=2"), audio("$url?a=1#t=2"))
        }
        val url = "https://a.example/a.mp3"
        assertEquals("the same one twice", listOf(url), audio("$url $url"))
        val many = (1..12).map { "https://a.example/$it.mp3" }
        val parsed = MessageLinks.parse(many.joinToString(" "))
        assertEquals("ten rows, then links", many.drop(10), MessageMentions.pieces(parsed.words, emptyMap()).filterIsInstance<MessageMentions.Piece.Link>().map { it.url })
    }

    @Test fun otherLinksStayLinks() {
        for (url in listOf("https://a.example/mp3", "https://a.example/?f=a.mp3", "https://a.mp3", "https://a.example/a.mp3/page", "https://wavlake.com/track/x", "https://youtu.be/x")) {
            assertEquals(listOf<MessageLinks.Token>(MessageLinks.Token.Web(url)), MessageLinks.parse(url).words)
        }
    }

    @Test fun itPlaysAsTheFeedDoesAndNamesNoFile() {
        val track = MessageAudio.track("https://user@a.example/private-name.mp3")
        assertEquals("https://user@a.example/private-name.mp3", track.id)
        assertEquals("Audio" to "a.example", track.title to track.artist)
        assertEquals("no place is remembered and no art is loaded", null to null, track.source to track.artworkUrl)
    }
}
