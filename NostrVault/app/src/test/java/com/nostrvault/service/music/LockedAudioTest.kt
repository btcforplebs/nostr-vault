package com.nostrvault.service.music

import android.content.Context
import com.nostrvault.data.model.MessageLinks
import com.nostrvault.data.model.MessageLine
import com.nostrvault.service.DMFile
import com.nostrvault.ui.screens.groups.GroupChatMedia
import io.mockk.mockk
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/** An encrypted audio file in a message: opened on Play, held in memory only, and played under a name with no key in it. */
class LockedAudioTest {
    private val key = "1".repeat(64)
    private fun link(name: String) = DMFile.fileLink("https://files.example/$name", key, "2".repeat(24), null, "audio/mpeg")
    private val context = mockk<Context>()
    private val opened = mutableListOf<String>()
    private val played = mutableListOf<PlayerTrack>()
    private var toggles = 0
    private var current: String? = null
    private var file = CompletableDeferred<ByteArray>()

    private fun TestScope.audio() = LockedAudio(
        scope = this,
        open = { _, link -> opened += link; file.await() },
        currentId = { current },
        play = { played += it; current = it.id },
        toggle = { toggles++ },
    )

    @Test fun nothingIsFetchedBeforePlay() = runTest {
        val audio = audio()
        runCurrent()
        assertEquals(emptyList<String>(), opened)
        assertNull(audio.opening.value)
        assertNull(audio.take(LockedAudio.id(link("a"))))
    }

    @Test fun playOpensItOnceAndHandsItOver() = runTest {
        val audio = audio()
        val id = LockedAudio.id(link("a"))
        audio.tap(context, link("a"))
        runCurrent()
        assertEquals(LockedAudio.Opening(id), audio.opening.value)
        file.complete(byteArrayOf(1, 2, 3))
        runCurrent()
        assertNull(audio.opening.value)
        assertEquals(listOf(id), played.map { it.id })
        assertNull("another item", audio.take("https://a.example/a.mp3"))
        assertArrayEquals(byteArrayOf(1, 2, 3), audio.take(id))
        assertNull("let go once taken", audio.take(id))

        audio.tap(context, link("a"))
        runCurrent()
        assertEquals("playing: a tap pauses it", 1 to 1, toggles to opened.size)
    }

    @Test fun theKeyStaysOutOfThePlayer() = runTest {
        file.complete(byteArrayOf(1))
        audio().tap(context, link("a"))
        runCurrent()
        val track = played.single().toString()
        assertFalse(track.contains(key))
        assertFalse(track.contains("files.example"))
        assertFalse(track.contains("nv-dm"))
    }

    @Test fun aSecondTapStopsTheDownload() = runTest {
        val audio = audio()
        audio.tap(context, link("a"))
        runCurrent()
        audio.tap(context, link("a"))
        file.complete(byteArrayOf(1))
        runCurrent()
        assertNull(audio.opening.value)
        assertEquals(emptyList<PlayerTrack>(), played)
    }

    @Test fun whatWasStartedMeanwhileKeepsPlaying() = runTest {
        val audio = audio()
        audio.tap(context, link("a"))
        runCurrent()
        current = "a song"
        file.complete(byteArrayOf(1))
        runCurrent()
        assertEquals(emptyList<PlayerTrack>(), played)
        assertNull(audio.take(LockedAudio.id(link("a"))))
    }

    @Test fun oneThatDoesNotOpenSaysSoAndCanBeTriedAgain() = runTest {
        val audio = audio()
        for (broken in listOf(CompletableDeferred<ByteArray>().apply { completeExceptionally(IOException("404")) }, CompletableDeferred(ByteArray(0)))) {
            file = broken
            audio.tap(context, link("a"))
            runCurrent()
            assertEquals(LockedAudio.Opening(LockedAudio.id(link("a")), failed = true), audio.opening.value)
        }
        file = CompletableDeferred(byteArrayOf(1))
        audio.tap(context, link("a"))
        runCurrent()
        assertEquals(1, played.size)
    }

    @Test fun aLockedOneInAGroupIsARowToo() {
        val locked = link("a")
        val parsed = MessageLinks.parse(GroupChatMedia.parts("Hear this $locked", emptyList()).text)
        assertEquals(listOf<MessageLinks.Token>(MessageLinks.Token.Audio(locked)), parsed.items)
        assertEquals(listOf<MessageLinks.Token>(MessageLinks.Token.Text("Hear this")), parsed.words)
        assertEquals("Audio", MessageLine.of(locked))
        val file = DMFile.fileLink("https://files.example/x", key, "2".repeat(24), null, "application/pdf")
        assertEquals("another locked file is named", "File", GroupChatMedia.parts(file, emptyList()).text)
    }
}
