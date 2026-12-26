package com.nostrvault.data.podcast

import com.nostrvault.data.audio.MusicTrackBuilder
import com.nostrvault.data.model.WebGate
import com.nostrvault.service.MirrorReply
import com.nostrvault.service.audio.AudioPublishPlan
import com.nostrvault.service.audio.AudioPublishPlan.Status
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.service.audio.PublishedAudio
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * F4 publish engine (design §1, P1-D): what we write, we read back with our own parsers, and the server rules. Same
 * cases as Apple MediaLogicTests AudioPublishTests + ShowPublishAsMeTests.
 */
class AudioPublishTest {
    private val owner = "1".repeat(64)
    private val showKey = "4".repeat(64)
    private val sha = "ab".repeat(32)
    private val audio = PublishedAudio(
        listOf("https://blossom.nostr.build/$sha.m4a", "https://blossom.primal.net/$sha.m4a"),
        "audio/mp4", sha, 48_211_933, 3127,
    )
    private val show = PodcastEventBuilder.Show(
        title = "Sand In The Streets", description = "Street music.", image = "https://img/a.jpg",
        websites = listOf("https://site"), owner = owner, guid = "show-guid", categories = listOf("Music"), language = "en",
    )

    private fun ev(t: AudioEventTemplate, by: String, id: String, at: Long = 1_000) =
        PodcastDiscoveryEvent(id, by, at, t.kind, t.tags, t.content)

    // ── Round trips through our readers ──

    @Test
    fun showAndEpisodeRoundTripThroughDiscoveryWithAVerifiedHost() {
        val episode = PodcastEventBuilder.Episode("Ep 3", "Third.", "# Notes", null, audio, 1_795_000_000, "ep-3")
        val lists = PodcastEventBuilder.ownerLists(listOf(showKey))
        assertEquals(listOf(10064, 10164), lists.map { it.kind })
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(
            ev(PodcastEventBuilder.show(show), showKey, "s"),
            ev(PodcastEventBuilder.episode(episode), showKey, "e"),
            ev(lists[0], owner, "l"),
        ))
        // The owner is a follow: the verified host lifts the show in.
        val r = index.result(PodcastGate(WebGate.Web(own = setOf("0".repeat(64)), web = setOf(owner))))
        assertEquals(1, r.shows.size)
        val s = r.shows[0]
        assertEquals("Sand In The Streets", s.title)
        assertEquals(listOf(owner), s.hosts)
        val e = s.episodes[0]
        assertEquals("Ep 3", e.title)
        assertEquals(audio.urls[0], e.audioUrl)
        assertEquals("audio/mp4", e.mimeType)
        assertEquals(3127, e.duration)
        assertEquals(1_795_000_000L, e.published)
        assertEquals(listOf<PodcastId>(PodcastId.Episode("ep-3")), e.podcastIds)
    }

    @Test
    fun anEditedEpisodeKeepsItsGuidAndReplacesTheOld() {
        val ep = PodcastEventBuilder.Episode(title = "Typo", audio = audio, publishedAt = 1, guid = "ep-1")
        val old = ev(PodcastEventBuilder.episode(ep), showKey, "a", 1)
        val new = ev(PodcastEventBuilder.episode(ep.copy(title = "Fixed")), showKey, "b", 2)
        assertEquals(listOf("Fixed"), PodcastNostrShowBuilder.show(showKey, listOf(old, new)).episodes.map { it.title })
    }

    @Test
    fun songRoundTripsThroughNostrTrack() {
        val song = MusicTrackBuilder.Song("song-1", "Gutter Bloom", "Logan", "Streets", "https://img/c.jpg", audio, listOf("Indie"))
        val t = MusicTrackBuilder.song(song)
        assertEquals(36787, t.kind)
        val track = NostrTrack.parse(t.kind, "x", owner, 1, t.tags)!!
        assertEquals("Gutter Bloom", track.title)
        assertEquals("Logan", track.artist)
        assertEquals("Streets", track.album)
        assertEquals("song-1", track.d)
        assertEquals(audio.urls[0], track.audioUrl)
        assertEquals(listOf(audio.urls[1]), track.fallbacks)
        assertEquals(3127, track.duration)
        assertEquals("https://img/c.jpg", track.artworkUrl)
        assertEquals(listOf("indie"), track.hashtags)
    }

    @Test
    fun songZapSplitsRoundTripAsZapTags() {
        val a = "a1".repeat(32); val b = "b2".repeat(32)
        val splits = listOf(com.nostrvault.data.audio.ZapSplit(a, null, 3.0), com.nostrvault.data.audio.ZapSplit(b, "wss://r.example", 1.5))
        val t = MusicTrackBuilder.song(MusicTrackBuilder.Song("song-2", "Split", audio = audio, zapSplits = splits))
        assertEquals(
            listOf(listOf("zap", a, "wss://relay.primal.net", "3"), listOf("zap", b, "wss://r.example", "1.5")),
            t.tags.filter { it[0] == "zap" },
        )
        assertEquals(listOf(a to 3.0, b to 1.5), NostrTrack.parse(t.kind, "x", owner, 1, t.tags)!!.zapSplits.map { it.pubkey to it.weight })
    }

    // ── Event shape ──

    @Test
    fun episodeCarriesEveryCopyAndAnImeta() {
        val t = PodcastEventBuilder.episode(PodcastEventBuilder.Episode(title = "E", audio = audio, publishedAt = 5, guid = "g"))
        assertEquals(audio.urls, t.tags.filter { it.first() == "audio" }.map { it[1] })
        assertEquals(
            listOf("imeta", "url ${audio.urls[0]}", "m audio/mp4", "x $sha", "size 48211933", "duration 3127", "fallback ${audio.urls[1]}"),
            t.tags.first { it.first() == "imeta" },
        )
    }

    @Test
    fun showNamesTheOwnerAsHostAndKeepsItsGuid() {
        val t = PodcastEventBuilder.show(show)
        assertTrue(listOf("p", owner, "host") in t.tags)
        assertTrue(listOf("i", "podcast:guid:show-guid") in t.tags)
        assertTrue(listOf("k", "podcast:guid") in t.tags)
        assertEquals("", t.content)
    }

    @Test
    fun showProfileIsSortedJson() {
        assertEquals(
            """{"about":"Street music.","name":"Sand In The Streets","picture":"https://img/a.jpg","website":"https://site"}""",
            PodcastEventBuilder.profile(show).content,
        )
    }

    @Test
    fun ownerListKeepsShowsAlreadyThere() {
        assertEquals(listOf("7".repeat(64), showKey), PodcastEventBuilder.adding(showKey, listOf("7".repeat(64), showKey.uppercase())))
    }

    @Test
    fun showServerListHasOnlyPublicServers() {
        val t = PodcastEventBuilder.serverList(listOf(
            "https://blossom.primal.net/", "fipsmesh://abc", "http://192.168.1.5:3355",
            "https://mac.local", "https://100.101.1.2", "https://blossom.primal.net",
        ))
        assertEquals(listOf(listOf("server", "https://blossom.primal.net")), t.tags)
    }

    // ── Plan ──

    @Test
    fun onlyAPublicServerLetsTheEventOut() {
        assertFalse(AudioPublishPlan.canPublish(mapOf("a" to Status.Failed("x"), "b" to Status.Sending)))
        assertTrue(AudioPublishPlan.canPublish(mapOf("a" to Status.Failed("x"), "b" to Status.Done("https://b/x"))))
        val rows = mapOf("a" to Status.Done("https://a/1"), "b" to Status.Failed("x"), "c" to Status.Done("https://c/1"))
        assertEquals(listOf("https://c/1", "https://a/1"), AudioPublishPlan.hostedUrls(listOf("c", "b", "a"), rows))
    }

    @Test
    fun vaultCapAndMime() {
        assertNull(AudioPublishPlan.vaultSkip(AudioPublishPlan.VAULT_CAP))
        assertNotNull(AudioPublishPlan.vaultSkip(AudioPublishPlan.VAULT_CAP + 1))
        assertEquals("audio/mp4", AudioPublishPlan.mime(forExtension = "M4A"))
        assertEquals("audio/mpeg", AudioPublishPlan.mime(forExtension = "mp3"))
        assertNull(AudioPublishPlan.mime(forExtension = "mov"))
        assertEquals("audio/mp4", AudioPublishPlan.mime("audio/x-m4a", "voice"))
        assertNull(AudioPublishPlan.mime("video/mp4", "clip"))
    }

    @Test
    fun mirrorAnswers() {
        assertNull("200/201: read the descriptor", MirrorReply.forStatus(200))
        assertEquals(MirrorReply.Unsupported, MirrorReply.forStatus(404))
        assertEquals(MirrorReply.Unsupported, MirrorReply.forStatus(501))
        assertEquals(MirrorReply.Refused(413), MirrorReply.forStatus(413))
    }

    // ── "Publish as me" (Logen 9f8514ac) ──

    @Test
    fun asMeSendsOnlyThe10154NeverTheOwnersProfileOrLists() {
        val kinds = ShowPublishFlow.showTemplates(show, ShowPublishFlow.Signer.AS_ME, listOf("wss://r"), listOf("https://s.com")).map { it.kind }
        assertEquals(listOf(PodcastDiscoveryKind.NATIVE_SHOW), kinds)
        val all = ShowPublishFlow.showTemplates(show, ShowPublishFlow.Signer.OWN_KEY, listOf("wss://r"), listOf("https://s.com")).map { it.kind }
        assertEquals(listOf(PodcastDiscoveryKind.NATIVE_SHOW, 0, 10002, 10063), all)
    }

    @Test
    fun showRelayListNeverNamesPrivateHostsOrPlainWs() {
        val relays = listOf(
            "wss://192.168.1.20:4869", "wss://mac-mini.tail1234.ts.net", "ws://relay.example.com",
            "wss://studio.local", "wss://10.0.0.5", "wss://relay.primal.net", "wss://relay.primal.net/",
        )
        val list = ShowPublishFlow.showTemplates(show, ShowPublishFlow.Signer.OWN_KEY, relays, emptyList())
            .single { it.kind == 10002 }
        assertEquals(listOf(listOf("r", "wss://relay.primal.net", "write")), list.tags)
    }

    @Test
    fun showRelayListFallsBackWhenNoPublicBroadcastRelayIsLeft() {
        val fallback = com.nostrvault.relay.RelayConfiguration.FALLBACK_WRITE_RELAYS
        assertEquals(fallback, ShowPublishFlow.showRelayListRelays(listOf("wss://192.168.1.20:4869", "ws://relay.example.com")))
        assertEquals(fallback, ShowPublishFlow.showRelayListRelays(emptyList()))
        assertEquals(listOf("wss://relay.primal.net"), ShowPublishFlow.showRelayListRelays(listOf("wss://mac.tail1.ts.net", "wss://relay.primal.net")))
    }

    @Test
    fun showRelayListIsBuiltFromBroadcastRelaysNotDesktopVaults() {
        // writeRelays puts every Desktop Vault host first; the show's public 10002 must not use it.
        val src = java.io.File("src/main/java/com/nostrvault/service/podcast/PodcastPublisher.kt").readText()
        val call = src.substringAfter("ShowPublishFlow.showTemplates(").substringBefore("\n")
        assertFalse(call, "writeRelays" in call)
        assertTrue(src.substringAfter("fun showRelays()").substringBefore("\n\n"), src.contains("showRelayListRelays(configStore.config.value.blastrRelays)"))
    }

    @Test
    fun asMeIsTheDefaultOnlyWhileTheSlotIsFree() {
        assertEquals(ShowPublishFlow.AsMeSlot.FREE, ShowPublishFlow.asMeSlot(false, true))
        assertEquals(ShowPublishFlow.AsMeSlot.TAKEN, ShowPublishFlow.asMeSlot(true, false))
        assertEquals(ShowPublishFlow.AsMeSlot.UNKNOWN, ShowPublishFlow.asMeSlot(false, false))
        assertEquals(ShowPublishFlow.Signer.AS_ME, ShowPublishFlow.defaultSigner(ShowPublishFlow.AsMeSlot.FREE))
        assertEquals(ShowPublishFlow.Signer.OWN_KEY, ShowPublishFlow.defaultSigner(ShowPublishFlow.AsMeSlot.UNKNOWN))
        assertNull(ShowPublishFlow.asMeBlocked(ShowPublishFlow.AsMeSlot.FREE))
        assertNotNull(ShowPublishFlow.asMeBlocked(ShowPublishFlow.AsMeSlot.TAKEN))
        assertTrue(ShowPublishFlow.isAsMe(owner.uppercase(), owner))
        assertFalse(ShowPublishFlow.isAsMe("", ""))
    }

    @Test
    fun ownerListNamesItselfSoTheHostClaimVerifies() {
        val list = PodcastEventBuilder.ownerLists(PodcastEventBuilder.adding(owner, listOf("b".repeat(64))))
        val lists = PodcastHostClaims.ownerLists(listOf(ev(list[0], owner, "1")))
        val shows = PodcastHostClaims.listedShows(lists[owner])
        assertTrue(owner in shows)
        assertTrue("existing shows stay listed", "b".repeat(64) in shows)
    }

    // ── Screen rules ──

    @Test
    fun fieldsAndSteps() {
        assertEquals(ShowPublishFlow.Step.KEEP_COPY, ShowPublishFlow.afterCreate(false))
        assertEquals(ShowPublishFlow.Step.PUBLISHING, ShowPublishFlow.afterCreate(true))
        assertNotNull(ShowPublishFlow.showProblem("  ", null, null))
        assertNotNull(ShowPublishFlow.showProblem("X", "http://img/a.jpg", null))
        assertNotNull(ShowPublishFlow.showProblem("X", null, "javascript:alert(1)"))
        assertNull(ShowPublishFlow.showProblem("X", "https://img/a.jpg", "https://site"))
        assertNull(ShowPublishFlow.showProblem("X", "", ""))
        assertEquals("Give the episode a title.", ShowPublishFlow.episodeProblem("", true, true))
        assertEquals("Give the song a title.", ShowPublishFlow.episodeProblem("", true, true, what = "song"))
        assertEquals("Pick an audio file.", ShowPublishFlow.episodeProblem("E", false, false))
        assertNotNull(ShowPublishFlow.episodeProblem("E", true, false))
        assertNull(ShowPublishFlow.episodeProblem("E", true, true))
        assertEquals(listOf("b".repeat(64)), ShowPublishFlow.removing("A".repeat(64), listOf("a".repeat(64), "b".repeat(64))))
        assertTrue(ShowPublishFlow.REMOVE_BODY.contains("can't take a key back"))
        assertNull(ShowPublishFlow.theftLine(0, "X"))
        assertTrue(ShowPublishFlow.theftLine(2, "X")!!.contains("2 events"))
        assertEquals("kept", ShowPublishFlow.guid("kept"))
    }

    @Test
    fun editKeepsTheGuidReadBackFromTheShow() {
        val t = PodcastEventBuilder.show(PodcastEventBuilder.Show(title = "S", owner = owner, guid = "kept-guid"))
        val built = PodcastNostrShowBuilder.show(showKey, listOf(PodcastDiscoveryEvent("s", showKey, 1, t.kind, t.tags, t.content)))
        assertEquals("kept-guid", built.guid)
        assertEquals("kept-guid", ShowPublishFlow.guid(built.guid))
        assertTrue(ShowPublishFlow.guid(null).isNotEmpty())
    }

    @Test
    fun draftRoundTripsAsJson() {
        val json = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }
        val d = show.copy(cohosts = listOf("c".repeat(64)))
        assertEquals(d, json.decodeFromString(PodcastEventBuilder.Show.serializer(), json.encodeToString(PodcastEventBuilder.Show.serializer(), d)))
    }

    /** A show is out only once a relay said OK to its 10154 (Tod, F4 item 3); loopback and ws:// can't answer. */
    @Test
    fun showIsOutOnlyOnceARelayTookIt() {
        assertEquals(
            listOf("wss://relay.example", "wss://two.example"),
            ShowPublishFlow.okRelays(listOf("wss://relay.example", " wss://relay.example ", "ws://10.0.2.2:10547", "wss://127.0.0.1:3355", "wss://two.example")),
        )
        assertTrue(ShowPublishFlow.landed(listOf(10154 to 1, 0 to 0), 10154))
        assertFalse("only the profile landed", ShowPublishFlow.landed(listOf(10154 to 0, 0 to 2), 10154))
        assertFalse("no relays at all", ShowPublishFlow.landed(emptyList(), 10154))
        assertTrue(ShowPublishFlow.landed(listOf(54 to 1), 54))
    }
}
