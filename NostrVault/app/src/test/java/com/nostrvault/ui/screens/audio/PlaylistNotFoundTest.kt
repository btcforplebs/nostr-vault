package com.nostrvault.ui.screens.audio

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NostrService
import com.nostrvault.service.audio.NostrPlaylist
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** An opened playlist whose songs don't come back says so and can be asked for again, instead of "Looking…" for good. */
@OptIn(ExperimentalCoroutinesApi::class)
class PlaylistNotFoundTest {
    private val dj = "d".repeat(64)
    private val list = NostrPlaylist("e1", dj, "mix", 1L, "Mix", null, null, listOf("36787:$dj:one"))

    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    @Test fun nothingFoundIsSaidAndOpeningItAgainAsksAgain() = runBlocking {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig())
        val nostr = mockk<NostrService>(relaxed = true)
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns emptyList()
        val vm = NostrPlaylistsViewModel(nostr, config)

        vm.open(list, emptyList(), emptySet())
        withTimeout(5_000) { vm.notFound.first { list.address in it } }

        val again = CompletableDeferred<Unit>()
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } coAnswers { again.await(); emptyList() }
        vm.open(list, emptyList(), emptySet())
        assertTrue("looking again", list.address !in vm.notFound.value)
        again.complete(Unit)
        withTimeout(5_000) { vm.notFound.first { list.address in it } }
        coVerify(exactly = 2) { nostr.queryRawEvents(any(), any(), any(), any(), any()) }
    }

    @Test fun theLineSaysWhichItIs() {
        assertEquals("No songs in this playlist", playlistEmptyLine(hasNoSongs = true, notFound = false))
        assertEquals("Looking for its songs…", playlistEmptyLine(hasNoSongs = false, notFound = false))
        assertTrue(playlistEmptyLine(hasNoSongs = false, notFound = true).startsWith("Couldn't find"))
    }
}
