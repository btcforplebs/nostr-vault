package com.nostrvault.service.podcast

import com.nostrvault.data.audio.MusicTrackBuilder
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.data.podcast.EpisodeAttempt
import com.nostrvault.data.podcast.PodcastEventBuilder
import com.nostrvault.data.podcast.ShowSigner
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.audio.PublishedAudio
import com.nostrvault.service.audio.PublishedSongs
import com.nostrvault.service.postOnceTaken
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkStatic
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** "Your song is out" / "Episode is out" only once a relay took it, and trying again never makes a second episode. */
class PublishOnceTakenTest {
    private val me = "a".repeat(64)
    private val show = "b".repeat(64)
    private var taken = false
    private var signed = 0
    private val sent = mutableListOf<NostrEvent>()
    private val file = "com.nostrvault.service.NostrServicePostOnceTakenKt"
    private val audio = PublishedAudio(listOf("https://m.example/x.mp3"), "audio/mpeg", "c".repeat(64), 10, 60)

    private fun event(kind: Int, by: String, tags: List<List<String>>) =
        NostrEvent("${++signed}".padStart(64, '0'), by, 1_800_000_000L + signed, kind, tags, "", "f".repeat(128))

    private val nostr = mockk<NostrService>(relaxed = true) {
        every { activeHexPubkey } returns me
        every { lockPostingAccount() } returns com.nostrvault.data.model.PostingAccount.Lock("npub1me", me)
        coEvery { signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } answers { event(firstArg(), me, thirdArg()) }
        coEvery { publishAwaitingOk(any(), any(), any()) } answers { sent += firstArg<NostrEvent>(); taken to "" }
    }
    private val signer = mockk<ShowSigner> {
        every { sign(any(), any(), any(), any(), any(), any()) } answers { event(firstArg(), show, thirdArg()) }
    }
    private val config = mockk<ConfigStore>(relaxed = true) {
        every { config } returns MutableStateFlow(HavenConfig(blastrRelays = listOf("wss://r.example")))
    }
    private val publisher = PodcastPublisher(mockk(relaxed = true), nostr, config, signer)

    @Before fun setUp() {
        mockkStatic(file)
        coEvery { nostr.postOnceTaken(any(), any()) } answers { sent += secondArg<NostrEvent>(); taken }
    }

    @After fun tearDown() = unmockkStatic(file)

    private suspend fun fails(block: suspend () -> Unit) =
        assertTrue(runCatching { block() }.exceptionOrNull() is PodcastPublisher.PublishError.NotOnRelays)

    private fun episode(title: String, at: Long) = PodcastEventBuilder.Episode(title = title, audio = audio, publishedAt = at, guid = "g")

    @Test fun `a song no relay took is not out, and is not shown in the Music tab`() = runTest {
        val song = MusicTrackBuilder.Song(d = "one", title = "Song", audio = audio)
        fails { publisher.publishSong(song, me) }
        assertNull(PublishedSongs.songs.value.firstOrNull { it.title == "Song" })
        taken = true
        publisher.publishSong(song, me)
        assertEquals(1, PublishedSongs.songs.value.count { it.title == "Song" })
        assertEquals("the same address both times", 1, sent.map { e -> e.tags.first { it[0] == "d" } }.distinct().size)
    }

    private fun episodeAgain(key: String) = runTest {
        val attempt = EpisodeAttempt()
        fails { publisher.publishEpisode(episode("Ep", 1), key, me, attempt) }
        val first = sent.last()
        taken = true
        publisher.publishEpisode(episode("Ep", 2), key, me, attempt)
        assertEquals("the very same event", listOf(first.id), sent.map { it.id }.distinct())
    }

    @Test fun `an episode as me that no relay took is not out, and trying again sends the same one`() = episodeAgain(me)

    @Test fun `an episode by the show key too`() = episodeAgain(show)

    private fun changed(key: String) = runTest {
        val attempt = EpisodeAttempt()
        fails { publisher.publishEpisode(episode("Ep", 1), key, me, attempt) }
        val first = sent.last()
        fails { publisher.publishEpisode(episode("Ep, fixed", 2), key, me, attempt) }
        assertEquals("the first stays known until it is taken back", first.id, attempt.sent?.event?.id)
        sent.clear()
        taken = true
        publisher.publishEpisode(episode("Ep, fixed", 3), key, me, attempt)
        val order = sent.distinctBy { it.id }
        assertEquals(listOf(5, 54), order.map { it.kind })
        assertEquals(listOf("e", first.id), order[0].tags[0])
        assertEquals(listOf("title", "Ep, fixed"), order[1].tags[0])
    }

    @Test fun `a changed episode takes the first try back before it goes out`() = changed(me)

    @Test fun `and by the show key`() = changed(show)
}
