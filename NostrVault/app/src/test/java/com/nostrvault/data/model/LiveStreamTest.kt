package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveStreamTest {

    private val host = "a".repeat(64)

    private fun stream(vararg tags: Pair<String, String>) =
        LiveStream.from(host, 1_700_000_000L, tags.map { listOf(it.first, it.second) })

    @Test fun `an event without a d tag is not a stream`() {
        assertNull(stream("title" to "No identifier"))
    }

    @Test fun `reads the tags it needs`() {
        val s = stream(
            "d" to "weekly-show",
            "title" to "Weekly Show",
            "summary" to "Every Monday",
            "image" to "https://example.com/cover.jpg",
            "streaming" to "https://example.com/live.m3u8",
            "status" to "LIVE",
            "current_participants" to "42",
        )!!
        assertEquals("Weekly Show", s.title)
        assertEquals(42, s.participants)
        assertEquals("live", s.status)
        assertEquals("30311:$host:weekly-show", s.address)
        assertTrue(s.isPlayableLive)
    }

    @Test fun `unplayable schemes are dropped rather than shown`() {
        // A tile whose URL the player cannot open can only disappoint.
        for (url in listOf("rtmp://example.com/live", "ftp://example.com/x", "zapcast:abc")) {
            val s = stream("d" to "x", "streaming" to url, "status" to "live")!!
            assertNull(url, s.streamingUrl)
            assertFalse(url, s.isPlayableLive)
        }
    }

    @Test fun `ended streams are not playable even with a url`() {
        val s = stream("d" to "x", "streaming" to "https://e/x.m3u8", "status" to "ended")!!
        assertFalse(s.isPlayableLive)
    }

    @Test fun `a missing status with a playable url counts as live`() {
        // A real bucket: a large share of events omit status entirely.
        val s = stream("d" to "x", "streaming" to "https://e/x.m3u8")!!
        assertTrue(s.isPlayableLive)
    }

    @Test fun `no streaming url means nothing to play`() {
        val s = stream("d" to "x", "status" to "live")!!
        assertFalse(s.isPlayableLive)
    }

    @Test fun `blank tag values are treated as absent`() {
        val s = stream("d" to "x", "title" to "   ", "current_participants" to "many")!!
        assertNull(s.title)
        assertNull(s.participants)
    }

    @Test fun `the relays tag names where the chat is`() {
        val s = LiveStream.from(host, 1L, listOf(
            listOf("d", "x"),
            listOf("relays", "wss://relay.damus.io", "wss://relay.snort.social", "https://not-a-relay"),
        ))!!
        // A stream's own hint is the only trustworthy source of its chat relay
        // — the relay everyone's docs name for this served zero chat when
        // measured. Non-websocket entries are not relays.
        assertEquals(listOf("wss://relay.damus.io", "wss://relay.snort.social"), s.chatRelays)
    }

    @Test fun `a web page is not a playable stream`() {
        // Seen live 2026-09-26: a youtube.com/live link in `streaming`.
        for (url in listOf("https://youtube.com/live/YbnlF1CRqok", "https://e/watch?v=x.m3u8")) {
            val s = stream("d" to "x", "streaming" to url, "status" to "live")!!
            assertNull(url, s.streamingUrl)
        }
        val signed = stream("d" to "x", "streaming" to "https://e/video.m3u8?token=abc")!!
        assertEquals("https://e/video.m3u8?token=abc", signed.streamingUrl)
    }

    @Test fun `a live event nobody has updated for an hour is off air`() {
        val s = stream("d" to "x", "streaming" to "https://e/x.m3u8", "status" to "live")!!
        assertTrue(s.isOnAirAt(1_700_000_000L + 60 * 60))
        assertFalse(s.isOnAirAt(1_700_000_000L + 60 * 60 + 1))
    }

    @Test fun `a live event dated far ahead is not on air forever`() {
        val far = LiveStream.from(host, 4_000_000_000L, listOf(listOf("d", "x"), listOf("status", "live")))!!
        assertFalse(far.isOnAirAt(1_700_000_000L))
        val drift = LiveStream.from(host, 1_700_000_000L + 600, listOf(listOf("d", "x")))!!
        assertTrue(drift.isOnAirAt(1_700_000_000L))
        val negative = LiveStream.from(host, -5L, listOf(listOf("d", "x")))!!
        assertFalse(negative.isOnAirAt(0L))
    }

    @Test fun `a stream past its ends time is off air`() {
        val s = stream("d" to "x", "streaming" to "https://e/x.m3u8", "ends" to "1700000100")!!
        assertTrue(s.isOnAirAt(1_700_000_099L))
        assertFalse(s.isOnAirAt(1_700_000_100L))
    }

    @Test fun `the first playable streaming tag wins, whatever its position`() {
        // zap.stream publishes HLS and moq:// side by side; order is not part
        // of the format.
        val hls = "https://api-uk.zap.stream/537a/hls/live.m3u8"
        val moq = "moq://api-uk.zap.stream:1443/"
        assertEquals(hls, stream("d" to "x", "streaming" to moq, "streaming" to hls)!!.streamingUrl)
        assertEquals(hls, stream("d" to "x", "streaming" to hls, "streaming" to moq)!!.streamingUrl)
        assertNull(stream("d" to "x", "streaming" to moq, "streaming" to "rtmp://e/live.m3u8")!!.streamingUrl)
    }

    @Test fun `the live frame leads the cover for the tile`() {
        val thumb = "https://api-uk.zap.stream/537a/thumb.webp?n=1791135949"
        val cover = "https://blossom.nogood.studio/6d5b"
        assertEquals(listOf(thumb, cover), stream("d" to "x", "image" to cover, "thumb" to thumb)!!.previewImageUrls)
        assertEquals(listOf(cover), stream("d" to "x", "image" to cover)!!.previewImageUrls)
        assertEquals(listOf(cover), stream("d" to "x", "thumb" to cover, "image" to cover)!!.previewImageUrls)
        assertEquals(
            emptyList<String>(),
            stream("d" to "x", "image" to " ", "thumb" to "data:image/png;base64,AA")!!.previewImageUrls,
        )
    }

    @Test fun `a stream with no relays tag falls back rather than failing`() {
        assertEquals(emptyList<String>(), stream("d" to "x")!!.chatRelays)
    }

    @Test fun `a service-signed stream names its Host tag as the streamer`() {
        // NoGood Radio, 2026-10-08: zap.stream signs with its own key and
        // names the streamer only in a `p` tag marked host (lowercase here).
        val service = "c".repeat(64)
        val streamer = "d".repeat(64)
        val s = LiveStream.from(service, 1L, listOf(
            listOf("d", "radio"),
            listOf("p", "e".repeat(64), "", "Speaker"),
            listOf("p", streamer, "", "host"),
        ))!!
        assertEquals(streamer, s.hostPubkey)
        assertEquals(service, s.authorPubkey)
        // Chat and naddr address the event the service signed.
        assertEquals("30311:$service:radio", s.address)
        assertTrue(s.isOf(setOf(service)) && s.isOf(setOf(streamer)))
    }

    @Test fun `a self-signed stream is its own host`() {
        val s = stream("d" to "x")!!
        assertEquals(host, s.hostPubkey)
        assertEquals(host, s.authorPubkey)
    }
}
