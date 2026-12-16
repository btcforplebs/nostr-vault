package com.nostrvault.data.model.groups

import com.nostrvault.data.model.QuoteRef
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Room music's `nv.nowplaying` wire: plain UTF-8 link, empty = stopped (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md). */
class NowPlayingWireTest {
    private val pk = "a".repeat(64)
    private val decoder = object : QuoteRef.Decoder {
        override fun noteToHex(note1: String): String? = null
        override fun neventToHex(nevent1: String): String? = null
        override fun naddrToCoordinate(naddr1: String): QuoteRef.Coordinate? = when (naddr1) {
            "naddr1song" -> QuoteRef.Coordinate(36787, pk, "track-1")
            "naddr1zap" -> QuoteRef.Coordinate(31337, pk, "z")
            "naddr1article" -> QuoteRef.Coordinate(30023, pk, "post")
            else -> null
        }
    }
    private fun bytes(s: String) = s.toByteArray(Charsets.UTF_8)

    @Test fun songLinkGoesAsPlainText() {
        assertEquals("nv.nowplaying", NowPlayingWire.TOPIC)
        val b = NowPlayingWire.encode("nostr:naddr1song", decoder)!!
        assertEquals("nostr:naddr1song", b.toString(Charsets.UTF_8))
        assertEquals(NowPlayingWire.Message.Playing("nostr:naddr1song"), NowPlayingWire.decode(b, NowPlayingWire.TOPIC, decoder))
        assertEquals(NowPlayingWire.Message.Playing("nostr:naddr1zap"), NowPlayingWire.decode(bytes("nostr:naddr1zap"), NowPlayingWire.TOPIC, decoder))
    }

    @Test fun stoppedIsEmpty() {
        assertArrayEquals(ByteArray(0), NowPlayingWire.encode(null, decoder))
        assertEquals(NowPlayingWire.Message.Stopped, NowPlayingWire.decode(ByteArray(0), NowPlayingWire.TOPIC, decoder))
    }

    @Test fun httpsFileOutOnTheWeb() {
        val url = "https://blossom.example.com/" + "b".repeat(64) + ".mp3"
        assertEquals(NowPlayingWire.Message.Playing(url), NowPlayingWire.decode(bytes(url), NowPlayingWire.TOPIC, decoder))
        assertNull(NowPlayingWire.encode("http://blossom.example.com/x.mp3", decoder))
        assertNull(NowPlayingWire.decode(bytes("https://127.0.0.1:3355/x.mp3"), NowPlayingWire.TOPIC, decoder))
        assertNull(NowPlayingWire.decode(bytes("https://localhost/x.mp3"), NowPlayingWire.TOPIC, decoder))
    }

    @Test fun refusesWhatIsNotASongLink() {
        listOf(
            "nostr:naddr1article", "nostr:naddr1nope", "naddr1song", "{\"link\":\"nostr:naddr1song\"}",
            "hello", "nostr:naddr1song extra", "https://example.com/" + "x".repeat(1100),
        ).forEach { assertNull(it, NowPlayingWire.decode(bytes(it), NowPlayingWire.TOPIC, decoder)) }
        assertNull(NowPlayingWire.decode(bytes("nostr:naddr1song"), "nostr.reaction", decoder))
        assertNull(NowPlayingWire.decode(byteArrayOf(0xC3.toByte(), 0x28), NowPlayingWire.TOPIC, decoder))
    }

    @Test fun newestPlayingIsShownAndStopClears() {
        val b = "b".repeat(64)
        var list = NowPlayingWire.apply(emptyList(), pk, NowPlayingWire.Message.Playing("nostr:naddr1song"), 1_000)
        list = NowPlayingWire.apply(list, b, NowPlayingWire.Message.Playing("nostr:naddr1zap"), 2_000)
        assertEquals(b, NowPlayingWire.shown(list)!!.pubkey)
        list = NowPlayingWire.apply(list, b, NowPlayingWire.Message.Stopped, 3_000)
        assertEquals(pk, NowPlayingWire.shown(list)!!.pubkey)
        // The same sender again replaces its own entry.
        list = NowPlayingWire.apply(list, pk, NowPlayingWire.Message.Playing("nostr:naddr1zap"), 4_000)
        assertEquals(1, list.size)
        assertNull(NowPlayingWire.shown(NowPlayingWire.apply(list, pk, NowPlayingWire.Message.Stopped, 5_000)))
    }

    @Test fun webTitleSkipsBlobHashes() {
        assertEquals("My Song", NowPlayingWire.webTitle("https://x.example/My%20Song.mp3"))
        assertEquals("Song", NowPlayingWire.webTitle("https://x.example/" + "c".repeat(64) + ".mp3"))
    }
}
