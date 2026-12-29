package com.nostrvault.ui.components

import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** An open post's pictures keep their boxes when a late parent gives its card a new key (Tron, #4162). */
class OpenPostBoxesTest {
    @Test fun `the open post gets the same boxes back when its card is made again`() {
        val held = OpenPostBoxes()
        val first = held.of("a", "a")!!
        assertSame(first, held.of("a", "a"))
    }

    @Test fun `a post still closing, or a line, has none and costs the open one nothing`() {
        val held = OpenPostBoxes()
        val a = held.of("a", "a")
        val b = held.of("b", "b")
        assertNotSame(a, b)
        assertNull(held.of("a", "b"))
        assertSame(b, held.of("b", "b"))
        assertNull(OpenPostBoxes().of("a", null))
    }

    @Test fun `the same post opened again starts over`() {
        val held = OpenPostBoxes()
        val first = held.of("a", "a")
        held.opened(null)
        assertNotSame(first, held.of("a", "a"))
    }

    /** Wiring, source-level: every threaded list draws its open line through the boxes it holds. */
    @Test fun `every threaded list holds them`() {
        val lists = File("src/main/java/com/nostrvault/ui/screens").walk().filter { it.name.endsWith(".kt") && it.readText().contains(Regex("\\bFeedThreadCard\\(\\s")) }.toList()
        assertTrue("$lists", lists.size >= 3)
        for (f in lists) assertTrue(f.name, f.readText().contains(Regex("expandedRow = \\{ note, _ -> openBoxes\\.Hold\\(note\\.id, ")))
        for (f in listOf("FeedNoteList", "HashtagsFeed", "byperson/ByPersonFeed")) {
            val text = File("src/main/java/com/nostrvault/ui/screens/feed/$f.kt").readText()
            assertTrue(f, text.contains("val openBoxes = com.nostrvault.ui.components.rememberOpenPostBoxes {"))
        }
    }
}
