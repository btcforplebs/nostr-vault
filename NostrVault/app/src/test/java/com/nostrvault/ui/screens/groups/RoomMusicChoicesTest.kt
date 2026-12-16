package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.QuoteRef
import com.nostrvault.data.music.WavlakeTrack
import com.nostrvault.service.audio.AudioSource
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.service.music.PlayerTrack
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** "Play in room" (room music step 2): what a song from the Audio tab or the player sends into the room. */
class RoomMusicChoicesTest {
    private val pk = "a".repeat(64)
    private val decoder = object : QuoteRef.Decoder {
        override fun noteToHex(note1: String): String? = null
        override fun neventToHex(nevent1: String): String? = null
        override fun naddrToCoordinate(naddr1: String): QuoteRef.Coordinate? =
            if (naddr1 == "naddr1song") QuoteRef.Coordinate(36787, pk, "t1") else null
    }
    private val naddr: (String) -> String? = { if (it == "36787:$pk:t1") "naddr1song" else null }

    private fun song() = NostrTrack.parse(
        36787, "e".repeat(64), pk, 1, listOf(listOf("d", "t1"), listOf("title", "Low Tide"), listOf("url", "https://cdn.example.com/a.mp3")),
    )!!

    @Test fun nostrSongSendsItsNaddrAndPlaysItsFile() {
        val c = RoomMusicChoices.nostr(song(), "Ann", naddr)
        assertEquals("Low Tide · Ann", c.title)
        assertEquals("nostr:naddr1song", c.link)
        assertEquals("https://cdn.example.com/a.mp3", c.url)
        assertNull(c.file)
    }

    @Test fun wavlakeSendsItsTrackPage() {
        val t = WavlakeTrack(id = "abc-123", title = "Song", artist = "Band", mediaUrl = "https://cdn.wavlake.com/abc.mp3")
        val c = RoomMusicChoices.wavlake(t, decoder)
        assertEquals("https://wavlake.com/track/abc-123", c.link)
        assertEquals("https://cdn.wavlake.com/abc.mp3", c.url)
        assertEquals("Song · Band", c.title)
    }

    @Test fun playerItemPicksTheRightLink() {
        val nostr = PlayerTrack("nostr:x", "Low Tide", "Ann", null, "https://cdn.example.com/a.mp3", null, source = AudioSource.NostrTrack("36787:$pk:t1"))
        assertEquals("nostr:naddr1song", RoomMusicChoices.of(nostr, decoder, naddr)!!.link)
        val wav = WavlakeTrack(id = "abc-123", title = "Song", artist = "Band", mediaUrl = "https://cdn.wavlake.com/abc.mp3")
        assertEquals("https://wavlake.com/track/abc-123", RoomMusicChoices.of(PlayerTrack.of(wav), decoder, naddr)!!.link)
        // A file with no public link still plays; the room just gets no now-playing note.
        val local = PlayerTrack("f", "File", "Me", null, "http://127.0.0.1:3355/x.mp3", null)
        val c = RoomMusicChoices.of(local, decoder, naddr)!!
        assertNull(c.link)
        assertEquals("http://127.0.0.1:3355/x.mp3", c.url)
    }

    @Test fun liveClipsWebAndEpisodesDontGo() {
        val base = PlayerTrack("x", "T", "A", null, "https://x.example/a.mp3", null)
        assertNull(RoomMusicChoices.of(base.copy(isLive = true), decoder, naddr))
        assertNull(RoomMusicChoices.of(base.copy(isVideo = true), decoder, naddr))
        assertNull(RoomMusicChoices.of(base.copy(isWeb = true), decoder, naddr))
        assertNull(RoomMusicChoices.of(base.copy(source = AudioSource.Episode("g")), decoder, naddr))
    }
}
