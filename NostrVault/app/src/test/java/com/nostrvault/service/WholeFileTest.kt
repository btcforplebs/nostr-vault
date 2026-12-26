package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** The follow list copies and the refused lists are the only ones there are: written whole, on the disk before the swap. */
class WholeFileTest {
    @get:Rule val tmp = TemporaryFolder()

    @Test
    fun `it replaces the file and leaves nothing behind`() {
        val file = File(tmp.root, "copies.json").apply { writeText("old") }
        File(tmp.root, "copies.json.new").writeText("cut off before")
        WholeFile.write(file, "né")
        assertEquals("né", file.readText())
        assertEquals(listOf("copies.json"), tmp.root.list()!!.toList())
    }

    @Test
    fun `it is on the disk before it takes the old one's place`() {
        val main = File("src/main/java/com/nostrvault/service")
        val source = File(main, "WholeFile.kt").readText()
        assertTrue(source.indexOf("fd.sync()") in 1 until source.indexOf("Files.move("))
        for (name in listOf("FollowingBackupService", "RefusedLists")) assertTrue(name, "WholeFile.write(" in File(main, "$name.kt").readText())
    }
}
