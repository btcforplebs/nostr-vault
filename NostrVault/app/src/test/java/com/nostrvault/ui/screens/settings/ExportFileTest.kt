package com.nostrvault.ui.screens.settings

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** A failed export never deletes or damages the file that was there before (Android hunt 2026-12-22, bug 9). */
class ExportFileTest {
    @get:Rule val tmp = TemporaryFolder()

    /** The picked file; null once deleted. */
    private var held: ByteArray? = ByteArray(0)
    private var readable = true
    /** How many of the next writes break after a few bytes. */
    private var breaks = 0
    private val modes = mutableListOf<String>()

    /** Like a provider that truncates only for "wt". */
    private fun open(mode: String): OutputStream {
        modes += mode
        val old = held ?: ByteArray(0)
        val broken = breaks > 0
        if (broken) breaks--
        if (mode == "wt") held = ByteArray(0)
        return object : ByteArrayOutputStream() {
            override fun write(b: ByteArray, off: Int, len: Int) {
                super.write(b, off, if (broken) minOf(len, 3) else len)
                val now = toByteArray()
                held = if (mode == "wt") now else now + old.drop(now.size)
                if (broken) throw IOException("disk full")
            }
        }
    }

    private val file = ExportFile(
        read = { if (!readable) throw IOException("no") else held?.let { ByteArrayInputStream(it) } },
        write = ::open,
        delete = { held = null },
        newTemp = { tmp.newFile() },
    )

    private val old = "the older and longer good backup".toByteArray()
    private val new = "new backup".toByteArray()
    private val made get() = tmp.newFile().apply { writeBytes(new) }

    @Test fun `a new file gets the export`() {
        file.save(made)
        assertArrayEquals(new, held)
    }

    @Test fun `a shorter export replaces the old file whole`() {
        held = old
        file.save(made)
        assertArrayEquals(new, held)
        assertEquals(listOf("wt"), modes)
    }

    @Test fun `a write that breaks partway puts the old file back`() {
        held = old
        breaks = 1
        val e = runCatching { file.save(made) }.exceptionOrNull()
        assertEquals("disk full", e?.message)
        file.discardIfEmpty()
        assertArrayEquals(old, held)
    }

    @Test fun `when the old file can't be put back the person is told`() {
        held = old
        breaks = 2
        assertEquals(ExportFile.NOT_PUT_BACK, runCatching { file.save(made) }.exceptionOrNull()?.message)
    }

    @Test fun `a new file that breaks partway is removed`() {
        breaks = 1
        assertTrue(runCatching { file.save(made) }.isFailure)
        assertNull(held)
    }

    @Test fun `a file nobody can read is neither written nor deleted`() {
        held = old
        readable = false
        assertEquals(ExportFile.UNREADABLE, runCatching { file.save(made) }.exceptionOrNull()?.message)
        file.discardIfEmpty()
        assertArrayEquals(old, held)
        assertEquals(emptyList<String>(), modes)
    }
}
