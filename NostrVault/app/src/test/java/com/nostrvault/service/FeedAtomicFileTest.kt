package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Feed snapshot / tab-cache files are replaced whole (FeedAtomicFile). */
class FeedAtomicFileTest {
    @get:Rule val folder = TemporaryFolder()

    @Test
    fun `write replaces the file and leaves no temp file behind`() {
        val target = File(folder.root, "feed_snapshot_me.json")
        target.writeText("old")
        FeedAtomicFile.write(target, "new")
        assertEquals("new", target.readText())
        assertEquals(listOf("feed_snapshot_me.json"), folder.root.list()!!.toList())
    }

    @Test
    fun `overlapping writers each leave one whole file`() {
        val target = File(folder.root, "feed_snapshot_me.json")
        val a = "a".repeat(200_000)
        val b = "b".repeat(200_000)
        val threads = (0 until 8).map { i -> Thread { repeat(20) { FeedAtomicFile.write(target, if (i % 2 == 0) a else b) } } }
        threads.forEach { it.start() }
        threads.forEach { it.join() }
        val text = target.readText()
        assertTrue("torn file: ${text.length} chars", text == a || text == b)
        assertEquals(listOf("feed_snapshot_me.json"), folder.root.list()!!.toList())
    }

    @Test
    fun `a write sweeps temp files a kill left behind, but not one still being written`() {
        val target = File(folder.root, "feed_snapshot_me.json")
        val orphan = File(folder.root, "feed_snapshot_me.json.123.tmp").apply {
            writeText("torn")
            setLastModified(System.currentTimeMillis() - FeedAtomicFile.ORPHAN_AGE_MS - 1_000)
        }
        val live = File(folder.root, "feed_snapshot_me.json.456.tmp").apply { writeText("in flight") }
        val other = File(folder.root, "feed_tab_other.json.789.tmp").apply {
            writeText("x")
            setLastModified(0)
        }
        FeedAtomicFile.write(target, "new")
        assertTrue(!orphan.exists())
        assertTrue(live.exists())
        assertTrue(other.exists())
        assertEquals("new", target.readText())
    }
}
