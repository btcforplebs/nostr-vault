package com.nostrvault.ui.screens.audio

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Boost and Comments stay with the song they were opened on when the player moves on (AN1 bug 7).
 * The sheets need a device, so this reads the source.
 */
class OpenedOnTest {
    private fun src(name: String) = File("src/main/java/com/nostrvault/ui/screens/$name").readText()

    @Test fun `the boost sheet pays the song it was opened on, from where it was`() {
        val s = src("audio/StreamPill.kt")
        val sheet = s.substringAfter("BoostSheet(\n").substringBefore("onDismiss")
        assertTrue(sheet, "track = opened.item" in sheet && "recipients = to.second" in sheet)
        assertFalse("the live position", "MusicPlayer" in sheet)
        assertTrue("stream.recipients(opened.item)" in s)
        // Drawn before the pill gives up on a track nobody can be paid for.
        assertTrue(s.indexOf("BoostSheet(\n") < s.indexOf("if (!shown ||"))
        assertTrue("StreamPill(t, shown = streams)" in src("music/NowPlayingSheet.kt"))
    }

    @Test fun `comments go to the song they were opened on`() {
        val s = src("audio/AudioCommentsButton.kt")
        assertTrue("it.item" in s.substringAfter("AudioCommentsView(\n").substringBefore("Modifier"))
        assertTrue(s.indexOf("AudioCommentsView(\n") < s.indexOf("target ?: return"))
    }
}
