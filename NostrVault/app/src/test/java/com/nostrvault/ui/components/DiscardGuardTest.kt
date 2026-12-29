package com.nostrvault.ui.components

import com.nostrvault.ui.screens.compose.meme.MemeEditorState
import com.nostrvault.ui.screens.compose.meme.MemeTextBox
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Back, Cancel or a swipe asks "Discard?" once a form holds something; an untouched one closes at once. */
class DiscardGuardTest {
    private var closed = 0
    private val guard = DiscardGuard()

    @Test fun `an untouched form closes at once`() {
        guard.leave { closed++ }
        assertEquals(1, closed)
        assertNull(guard.asking)
    }

    @Test fun `a filled one asks, and Keep Editing keeps it`() {
        guard.changed = true
        guard.leave { closed++ }
        assertEquals(0, closed)
        assertNotNull(guard.asking)
        guard.keepEditing()
        assertNull(guard.asking)
        assertEquals(0, closed)
    }

    @Test fun `Discard closes once`() {
        guard.changed = true
        guard.leave { closed++ }
        guard.discard()
        guard.discard()
        assertEquals(1, closed)
    }

    @Test fun `spaces alone are nothing filled in`() {
        assertFalse(DiscardGuard.filledIn("", "  ", "\n"))
        assertTrue(DiscardGuard.filledIn("", "a"))
    }

    @Test fun `a meme counts as changed once a caption is typed or a box moved`() {
        val state = MemeEditorState()
        assertFalse("still loading", state.changed)
        state.opened = MemeTextBox.starting(2)
        state.boxes = state.opened
        assertFalse(state.changed)
        state.boxes = state.opened.map { it.copy(text = "hi") }
        assertTrue(state.changed)
        state.boxes = state.opened.drop(1)
        assertTrue(state.changed)
        state.boxes = state.opened
        assertFalse("back as it opened", state.changed)
    }

    /** The screens can't run here, so this checks that each way out goes through the guard. */
    @Test fun `every way out of the forms asks`() {
        val screens = File("src/main/java/com/nostrvault/ui/screens")
        fun src(path: String) = File(screens, path).readText()
        val sell = src("MarketplaceSellScreen.kt")
        assertTrue(sell.contains("IconButton(onClick = { guard.leave(onDone) }") && sell.contains("DiscardOnBack(guard, onDone)"))
        val episode = src("podcasts/publish/PodcastNewEpisodePage.kt")
        assertTrue(episode.contains("guard.leave(onBack) })") && episode.contains("DiscardOnBack(guard, onBack)"))
        assertTrue(src("audio/publish/NewSongPage.kt").contains("TextButton(onClick = { guard.leave(onClose) }"))
        val divine = src("compose/ModeComposeScreen.kt")
        assertTrue(divine.contains("drafts ?: return guard.leave(onDone)") && divine.contains("DiscardOnBack(guard, onDone)"))
        assertTrue(src("compose/meme/MemeSheet.kt").contains("guard.leave {"))
        // The song form opens only in the sheet that asks.
        val opens = screens.walkTopDown().filter { it.extension == "kt" && Regex("""(?<!fun )NewSongPage\(""").containsMatchIn(it.readText()) }
        assertEquals(listOf("NewSongSheet.kt"), opens.map { it.name }.toList())
    }
}
