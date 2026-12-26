package com.nostrvault.service

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.IOException

class RangedVideoReaderTest {
    private val file = ByteArray(5_000_000) { (it % 251).toByte() }

    private fun reader(budget: Long = RangedVideoReader.BUDGET, asked: MutableList<LongRange> = mutableListOf()) =
        RangedVideoReader({ start, end ->
            asked += start..end
            val last = minOf(end, file.size - 1L)
            RangedVideoReader.RangeAnswer(file.copyOfRange(start.toInt(), last.toInt() + 1), file.size.toLong())
        }, budget)

    @Test
    fun readsTheHeaderAndTheEndOnly() {
        val asked = mutableListOf<LongRange>()
        val r = reader(asked = asked)
        assertEquals(file.size.toLong(), r.size())
        val head = ByteArray(1000)
        assertEquals(1000, r.readAt(0, head, 0, 1000))
        assertArrayEquals(file.copyOfRange(0, 1000), head)
        // The index at the end of a moov-last MP4.
        val tail = ByteArray(70_000)
        val at = file.size - 70_000L
        assertEquals(70_000, r.readAt(at, tail, 0, tail.size))
        assertArrayEquals(file.copyOfRange(at.toInt(), file.size), tail)
        // One request for the head (it fills the size), one or two for the tail; never the middle.
        assertTrue("asked $asked", asked.size <= 3)
        assertTrue(r.bytesRead < 600_000)
    }

    @Test
    fun readsAcrossBlocks() {
        val r = reader()
        val buf = ByteArray(300_000)
        assertEquals(300_000, r.readAt(10, buf, 0, buf.size))
        assertArrayEquals(file.copyOfRange(10, 300_010), buf)
    }

    @Test
    fun stopsAtTheEnd() {
        val r = reader()
        val buf = ByteArray(100)
        assertEquals(-1, r.readAt(file.size.toLong(), buf, 0, 100))
        assertEquals(40, r.readAt(file.size - 40L, buf, 0, 100))
    }

    @Test
    fun failsPastItsBudget() {
        val r = reader(budget = 600_000)
        val buf = ByteArray(1_000_000)
        try {
            r.readAt(0, buf, 0, buf.size)
            fail("read past its budget")
        } catch (e: IOException) {
            assertTrue(r.bytesRead <= 600_000)
        }
    }

    @Test
    fun refusesAnAnswerWithoutContentRange() {
        val r = RangedVideoReader({ _, _ -> RangedVideoReader.RangeAnswer(ByteArray(10), -1) })
        try {
            r.size()
            fail("no Content-Range accepted")
        } catch (_: IOException) {
        }
    }

    @Test
    fun aServerThatCapsRepliesStillReadsTheWholeFile() {
        val r = RangedVideoReader({ start, end ->
            val last = minOf(end, start + 99_999, file.size - 1L)
            RangedVideoReader.RangeAnswer(file.copyOfRange(start.toInt(), last.toInt() + 1), file.size.toLong())
        }, budget = 10_000_000)
        val buf = ByteArray(400_000)
        var at = 0L
        while (at < buf.size) {
            val n = r.readAt(at, buf, at.toInt(), (buf.size - at).toInt())
            assertTrue("short read at $at", n > 0)
            at += n
        }
        assertArrayEquals(file.copyOfRange(0, 400_000), buf)
        val tail = ByteArray(10)
        assertEquals(10, r.readAt(file.size - 10L, tail, 0, 10))
    }
}
