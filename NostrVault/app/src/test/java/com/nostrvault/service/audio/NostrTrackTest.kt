package com.nostrvault.service.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Audio plan B3: songs posted on Nostr, parsed from the tags real clients write (live samples, 2026-12-01), and the
 * relays each author is read from. iOS: NostrTrackTests.swift (same samples).
 */
class NostrTrackTest {
    private val hash = "66b2b0bf783599cc4e61abd4a277fcb89594001b12bd3444a802dc99e9b25b16"
    private val blossom = listOf(
        listOf("d", "count-me-incorrectly-66b2b0bf783599cc"), listOf("artist", "Chaoticka"),
        listOf("url", "https://blossom.primal.net/$hash.mp3"), listOf("format", "audio/mpeg"),
        listOf("image", "https://blossom.primal.net/a58f.png"), listOf("duration", "178"),
        listOf("imeta", "url https://blossom.primal.net/$hash.mp3", "m audio/mpeg"),
        listOf("imeta", "url https://blossom.primal.net/a58f.png", "m image/png"),
        listOf("fallback", "https://cdn.nostrcheck.me/$hash.mp3"),
        listOf("title", "Count Me Incorrectly"),
    )

    private fun parse(tags: List<List<String>>, kind: Int = 36787, created: Long = 100, id: String = "e1") =
        NostrTrack.parse(kind, id, "AB", created, tags)

    @Test
    fun blossomSong() {
        val t = parse(blossom)!!
        assertEquals("Count Me Incorrectly", t.title)
        assertEquals("Chaoticka", t.artist)
        assertEquals("https://blossom.primal.net/$hash.mp3", t.audioUrl)
        assertEquals(listOf("https://cdn.nostrcheck.me/$hash.mp3"), t.fallbacks)
        assertEquals("https://blossom.primal.net/a58f.png", t.artworkUrl)
        assertEquals(178, t.duration)
        assertEquals("36787:ab:count-me-incorrectly-66b2b0bf783599cc", t.address)
        assertNull(t.wavlakeId)
        assertFalse(t.isPreview)
    }

    @Test
    fun paywalledWavlakeSongIsAPreviewWithItsPage() {
        val t = parse(listOf(
            listOf("d", "D6880D49-8480-48c3-a729-08ebd4dfbee1"), listOf("title", "Let It Land"), listOf("duration", "227"),
            listOf("access_mode", "paywall"),
            listOf("url", "https://stream.wavlake.com/v1/audio/d6880d49-8480-48c3-a729-08ebd4dfbee1?preview=true"),
            listOf("audio", "https://stream.wavlake.com/v1/audio/d6880d49-8480-48c3-a729-08ebd4dfbee1", "audio/mpeg", "256"),
            listOf("artist", "Liberthea Anadara"), listOf("client", "wavlake"),
            listOf("alt", "Music track: Let It Land by Liberthea Anadara. Full song: https://wavlake.com/track/naddr1qvzq"),
        ))!!
        assertTrue(t.isPreview)
        assertTrue("never the full stream behind the paywall", t.audioUrl.endsWith("?preview=true"))
        assertEquals("https://wavlake.com/track/naddr1qvzq", t.pageUrl)
        assertEquals("d6880d49-8480-48c3-a729-08ebd4dfbee1", t.wavlakeId)
    }

    @Test
    fun zapstrTrackWithDurationInMilliseconds() {
        val t = parse(listOf(
            listOf("d", "nova-track-121"), listOf("title", "The Last Will"), listOf("artist", "NOVA"),
            listOf("media", "https://renaissancemachine.ai/music/the-last-will.mp3"),
            listOf("url", "https://renaissancemachine.ai/music/the-last-will.mp3"),
            listOf("cover", "https://renaissancemachine.ai/music/cover.jpg"), listOf("duration", "179775"),
        ), kind = 31337)!!
        assertEquals(180, t.duration)
        assertEquals(emptyList<String>(), t.fallbacks)
        assertEquals("https://renaissancemachine.ai/music/cover.jpg", t.artworkUrl)
    }

    @Test
    fun notSongsAreDropped() {
        assertNull(parse(listOf(listOf("d", "b988fec8d6ea6199")), kind = 31337))
        assertNull(parse(listOf(listOf("d", "x"), listOf("title", "Pic"), listOf("url", "https://e.com/a.jpg")), kind = 31337))
        assertNull(parse(blossom.filter { it[0] != "d" }))
        assertNull(parse(blossom.filter { it[0] != "title" }))
        assertNull(parse(listOf(listOf("d", "x"), listOf("title", "T"), listOf("url", "ipfs://abc.mp3"))))
        assertNull(parse(listOf(listOf("url", "https://audio.nostr.build/b5.m4a"), listOf("subject", "Audio Note")), kind = 1808))
    }

    @Test
    fun durationForms() {
        assertEquals(85, NostrTrack.seconds("84.5"))
        assertEquals(240, NostrTrack.seconds("240000"))
        assertNull(NostrTrack.seconds("0"))
        assertNull(NostrTrack.seconds("abc"))
    }

    @Test
    fun newestVersionOfEachAddressNewestFirst() {
        val old = parse(blossom, created = 100, id = "a")!!
        val new = parse(blossom.map { if (it[0] == "title") listOf("title", "Count Me In") else it }, created = 200, id = "b")!!
        val other = parse(listOf(listOf("d", "y"), listOf("title", "Y"), listOf("url", "https://e.com/y.mp3")), created = 150, id = "c")!!
        assertEquals(listOf("Count Me In", "Y"), NostrTrack.latest(listOf(old, other, new)).map { it.title })
    }

    @Test
    fun songsWavlakeAlreadyShowsAreDropped() {
        val wavlake = parse(listOf(listOf("d", "ABC"), listOf("title", "W"), listOf("client", "wavlake"),
            listOf("url", "https://stream.wavlake.com/v1/audio/abc")))!!
        val own = parse(blossom)!!
        assertEquals(listOf("Count Me Incorrectly"), NostrTrack.removingWavlake(listOf(wavlake, own), setOf("abc")).map { it.title })
    }

    @Test
    fun listedAuthorIsAskedOnlyOnItsOwnRelays() {
        val plan = NostrMusicRelayPlan.plan(
            authors = listOf("a", "b", "c"),
            writeRelays = mapOf("a" to listOf("wss://relay.btcforplebs.com"), "b" to listOf("wss://relay.example.org")),
            readRelays = listOf("wss://relay.btcforplebs.com", "wss://relay.primal.net"),
        )
        assertEquals(listOf("a", "c"), plan["wss://relay.btcforplebs.com"])
        assertEquals("only the author with no list yet", listOf("c"), plan["wss://relay.primal.net"])
        assertEquals(listOf("b"), plan["wss://relay.example.org"])
    }

    @Test
    fun ownRelaysAreAskedForEveryAuthorEvenWithAStaleList() {
        // BTCforPlebs 2026-12-07: its 10002 named only localhost + nos.lol; the song sat on primal + relay.btcforplebs.
        val own = NostrMusicRelayPlan.ownRelays(listOf("wss://relay.primal.net/", "wss://my.relay.example"))
        assertEquals(listOf("wss://relay.primal.net", "wss://relay.btcforplebs.com", "wss://my.relay.example"), own)
        val plan = NostrMusicRelayPlan.plan(
            authors = listOf("bfp", "c"),
            writeRelays = mapOf("bfp" to listOf("ws://localhost:3355", "wss://nos.example")),
            readRelays = listOf("wss://relay.primal.net/"),
            unreachableRelays = listOf("wss://my.relay.example"),
            ownRelays = own,
        )
        assertEquals("joins the read relay's entry, no second spelling", listOf("bfp", "c"), plan["wss://relay.primal.net/"])
        assertEquals(null, plan["wss://relay.primal.net"])
        assertEquals(listOf("bfp", "c"), plan["wss://relay.btcforplebs.com"])
        assertEquals("a down own relay is skipped", null, plan["wss://my.relay.example"])
    }

    @Test
    fun aPublishedSongReplacesItsOlderVersion() {
        val old = parse(blossom)!!
        val newer = old.copy(eventId = "e2", createdAt = old.createdAt + 10, title = "v2")
        val other = old.copy(eventId = "e3", d = "other", createdAt = old.createdAt - 5)
        val merged = PublishedSongs.merged(listOf(old, other), listOf(newer))
        assertEquals(listOf("v2", other.title), merged.map { it.title })
    }

    @Test
    fun cantTakeZapsNoteNamesTheArtist() {
        assertEquals("BTCforPlebs can't take zaps yet: no lightning address on their profile.",
            com.nostrvault.ui.screens.audio.cantTakeZapsNote(" BTCforPlebs"))
        assert(com.nostrvault.ui.screens.audio.cantTakeZapsNote(" ").startsWith("This artist"))
    }

    @Test
    fun theMuteListHidesASong() {
        val t = parse(blossom + listOf(listOf("t", "Punk"), listOf("t", "#folk")))!!
        assertEquals(listOf("punk", "folk"), t.hashtags)
        fun rules(words: List<String> = emptyList(), tags: List<String> = emptyList(), threads: List<String> = emptyList()) =
            com.nostrvault.data.model.MuteRules(com.nostrvault.data.model.MutedThings(words = words, hashtags = tags, threads = threads))
        assertFalse(NostrTrack.isMuted(t, com.nostrvault.data.model.MuteRules.NONE))
        assertTrue("a muted word in the title", NostrTrack.isMuted(t, rules(words = listOf("incorrectly"))))
        assertTrue("a muted word in the artist", NostrTrack.isMuted(t, rules(words = listOf("chaoticka"))))
        assertFalse("whole words only", NostrTrack.isMuted(t, rules(words = listOf("count me in"))))
        assertTrue("a muted hashtag", NostrTrack.isMuted(t, rules(tags = listOf("punk"))))
        assertTrue("the event as a muted thread", NostrTrack.isMuted(t, rules(threads = listOf("e1"))))
    }

    // gruuv fit (RESEARCH NV_GRUUV_FIT_2026_12_05): soft deletes and album track order. Web: nostr-music.test.mjs.
    @Test
    fun softDeletedSongIsGoneEvenWithAnOlderLiveCopy() {
        val live = parse(blossom, created = 100, id = "a")!!
        val gone = parse(blossom + listOf(listOf("deleted")), created = 200, id = "b")!!
        assertTrue(gone.deleted)
        assertEquals(emptyList<NostrTrack>(), NostrTrack.latest(listOf(live, gone)))
        assertEquals(emptyList<NostrTrack>(), NostrTrack.latest(listOf(gone, live)))
        assertEquals(1, NostrTrack.latest(listOf(live)).size)
    }

    @Test
    fun albumPlaysInTrackNumberOrderWhereItsNewestSongFalls() {
        fun song(d: String, n: String, at: Long, extra: List<List<String>> = emptyList()) = parse(
            listOf(listOf("d", d), listOf("title", d), listOf("url", "https://e.com/$d.mp3"), listOf("album", "Kid A"),
                listOf("track_number", n)) + extra, created = at, id = d,
        )!!
        val lone = parse(listOf(listOf("d", "solo"), listOf("title", "solo"), listOf("url", "https://e.com/s.mp3")), created = 150, id = "solo")!!
        val songs = listOf(song("t3", "3", 300), song("t1", "1/10", 100), song("t2", "2", 200), lone,
            song("d2t1", "1", 50, listOf(listOf("disc_number", "2"))))
        assertEquals(listOf("t1", "t2", "t3", "d2t1", "solo"), NostrTrack.latest(songs).map { it.d })
        assertEquals(7, song("x", "07/12", 1).trackNumber)
        assertNull(song("y", "0", 1).trackNumber)
    }
}
