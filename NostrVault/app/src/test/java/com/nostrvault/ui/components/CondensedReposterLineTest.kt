package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * #4007: a reposted note in Threaded View showed only a small repost mark,
 * never who reposted it. The wiring is checked in the source, because the
 * Compose tree needs a device.
 */
class CondensedReposterLineTest {
    private fun source(path: String) = File("src/main/java/com/nostrvault/ui/$path").readText()

    private val line = source("components/CondensedNoteLine.kt")

    @Test
    fun aRepostedNotesLineNamesTheReposter() {
        assertTrue(line.contains("note.repostedBy?.let { CondensedReposterLine(it, reposterProfile, onProfileClick) }"))
        assertFalse("the name replaces the bare mark", line.contains("if (note.repostedBy != null)"))
    }

    @Test
    fun everyCallerPassesTheReposterProfile() {
        val callers = File("src/main/java").walk()
            .filter { it.extension == "kt" && it.name != "CondensedNoteLine.kt" }
            .filter { Regex("""(?m)^\s*CondensedNoteLine\(""").containsMatchIn(it.readText()) }.toList()
        assertEquals(setOf("FeedThreadCard.kt", "ThreadedReplyNode.kt"), callers.map { it.name }.toSet())
        for (file in callers) {
            assertTrue(file.name, file.readText().contains("reposterProfile = shown.repostedBy?.let("))
        }
    }

    @Test
    fun theLineShowsTheShortKeyUntilTheNameLoads() {
        val key = "a".repeat(58) + "bcdef0"
        assertEquals("npub…bcdef0", reposterName(key, null))
    }

    @Test
    fun theLineKeepsItsHeightAndCutsALongName() {
        val src = source("components/CondensedReposterLine.kt")
        assertTrue("set height", src.contains(".height(height)"))
        assertTrue("one line", src.contains("maxLines = 1"))
        assertTrue("cut off", src.contains("overflow = TextOverflow.Ellipsis"))
        assertTrue("reposted stays", src.contains("weight(1f, fill = false)"))
    }

    @Test
    fun onlyTheLineItselfTakesTheTap() {
        val src = source("components/CondensedReposterLine.kt")
        assertTrue(src.contains("minimumTouchTargetSize = DpSize.Zero"))
        assertTrue(src.contains("{ onProfileClick(reposter) }"))
    }
}
