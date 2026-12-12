package com.nostrvault.data.model

import com.nostrvault.data.model.MediaPolicy.LowDataMode
import com.nostrvault.data.model.MediaPolicy.PhotoPurpose
import com.nostrvault.data.model.MediaPolicy.PhotoSource
import com.nostrvault.data.model.MediaPolicy.VideoPlan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The shared vectors in `docs/media-engine-rules.md`, read from the doc itself,
 * so Android can't drift from Apple and web: there is one table, not a copy.
 */
class MediaPolicyTest {
    private val doc = File("../../docs/media-engine-rules.md").readText()

    /** The body rows of the first table after [heading]. */
    private fun rows(heading: String): List<List<String>> {
        val start = doc.indexOf(heading)
        assertTrue("no '$heading' in the rules doc", start >= 0)
        return doc.substring(start).lineSequence()
            .dropWhile { !it.startsWith("|") }
            .takeWhile { it.startsWith("|") }
            .drop(2) // header + |---|
            .map { line -> line.trim().trim('|').split('|').map { it.trim() } }
            .toList()
    }

    private fun bytes(cell: String): Long? = when {
        cell == "?" -> null
        cell.endsWith(" MB + 1") -> cell.removeSuffix(" MB + 1").toLong() * 1_000_000 + 1
        cell.endsWith(" MB") -> cell.removeSuffix(" MB").toLong() * 1_000_000
        else -> error("unknown bytes cell '$cell'")
    }

    private fun yes(cell: String): Boolean = when (cell) {
        "yes" -> true
        "no" -> false
        else -> error("unknown yes/no cell '$cell'")
    }

    @Test
    fun photoVectorsFromTheSharedDoc() {
        val rows = rows("`photo(purpose, bytes, hasSmall, lowData) -> source`")
        assertTrue("expected the photo vectors", rows.size >= 11)
        for ((purpose, size, small, low, want) in rows) {
            val lowData = yes(low)
            // "feed, tapped": the photo after a tap.
            val tapped = purpose.endsWith(", tapped")
            val use = PhotoPurpose.valueOf(purpose.removeSuffix(", tapped").uppercase())
            val source = MediaPolicy.photoSource(use, bytes(size), yes(small), lowData, tapped)
            val expected = when {
                want.startsWith("original") -> PhotoSource.ORIGINAL
                want == "small" -> PhotoSource.SMALL
                want == "tap" -> PhotoSource.TAP
                else -> error("unknown source '$want'")
            }
            val row = "$purpose $size small=$small low=$low"
            assertEquals(row, expected, source)
            val cap = if (want.contains("(cap 5 MB)")) MediaPolicy.LOW_DATA_PHOTO_CAP else 0L
            if (source == PhotoSource.ORIGINAL) assertEquals("$row cap", cap, MediaPolicy.photoReadCap(use, source, lowData, tapped))
        }
    }

    @Test
    fun videoVectorsFromTheSharedDoc() {
        val rows = rows("`video(bytes, lowData) -> plan`")
        assertTrue("expected the video vectors", rows.size >= 5)
        for ((size, low, want) in rows) {
            val expected = when (want) {
                "preload, play on tap" -> VideoPlan.PRELOAD
                "still, then tap" -> VideoPlan.STILL_THEN_TAP
                "still only" -> VideoPlan.STILL_ONLY
                else -> error("unknown plan '$want'")
            }
            assertEquals("$size low=$low", expected, MediaPolicy.videoPlan(bytes(size), yes(low)))
        }
    }

    @Test
    fun tappedOrFullIsAlwaysTheOriginal() {
        assertEquals(PhotoSource.ORIGINAL, MediaPolicy.photoSource(PhotoPurpose.GRID, 9_000_000, hasSmall = true, lowData = true, tapped = true))
        assertEquals(PhotoSource.ORIGINAL, MediaPolicy.photoSource(PhotoPurpose.FULL, null, hasSmall = false, lowData = true))
        assertEquals(0L, MediaPolicy.photoReadCap(PhotoPurpose.GRID, PhotoSource.SMALL, lowData = true))
        assertEquals(0L, MediaPolicy.photoReadCap(PhotoPurpose.GRID, PhotoSource.ORIGINAL, lowData = false))
        assertEquals(0L, MediaPolicy.photoReadCap(PhotoPurpose.FEED, PhotoSource.ORIGINAL, lowData = true, tapped = true))
        assertEquals(0L, MediaPolicy.photoReadCap(PhotoPurpose.FULL, PhotoSource.ORIGINAL, lowData = true))
    }

    @Test
    fun lowDataSwitch() {
        assertEquals(LowDataMode.AUTO, LowDataMode.normalized(null))
        assertEquals(LowDataMode.AUTO, LowDataMode.normalized("bogus"))
        assertEquals(LowDataMode.ON, LowDataMode.normalized("on"))
        assertTrue(MediaPolicy.lowDataOn(LowDataMode.AUTO, constrained = true))
        assertFalse(MediaPolicy.lowDataOn(LowDataMode.AUTO, constrained = false))
        assertTrue(MediaPolicy.lowDataOn(LowDataMode.ON, constrained = false))
        assertFalse(MediaPolicy.lowDataOn(LowDataMode.OFF, constrained = true))
    }

    @Test
    fun noAutoplayAndNoDecorInLowData() {
        assertFalse(MediaPolicy.VIDEOS_AUTOPLAY)
        assertTrue(MediaPolicy.loadsDecor(lowData = false))
        assertFalse(MediaPolicy.loadsDecor(lowData = true))
    }

    @Test
    fun sizeLabel() {
        assertEquals("6.2 MB", MediaPolicy.sizeLabel(6_200_000))
        assertEquals("950 KB", MediaPolicy.sizeLabel(950_000))
        assertNull(MediaPolicy.sizeLabel(null))
        assertNull(MediaPolicy.sizeLabel(0))
    }

    @Test
    fun hintReadsOnlyItsOwnUrl() {
        val tags = listOf(
            listOf("imeta", "url https://a.test/1.jpg", "size 6200000", "thumb https://a.test/1-s.jpg", "dim 400x200"),
            listOf("imeta", "url https://a.test/2.mp4", "image https://a.test/2.jpg", "x " + "AB".repeat(32), "thumb ftp://nope"),
        )
        val one = MediaHint.of(tags, "https://a.test/1.jpg")!!
        assertEquals(6_200_000L, one.bytes)
        assertEquals("https://a.test/1-s.jpg", one.smallCopy)
        assertEquals(2f, one.aspect)
        val two = MediaHint.of(tags, "https://a.test/2.mp4")!!
        assertNull(two.bytes)
        assertNull(two.thumb)
        assertEquals("https://a.test/2.jpg", two.poster)
        assertEquals("ab".repeat(32), two.sha256)
        assertNull(MediaHint.of(tags, "https://a.test/3.jpg"))
    }

    @Test
    fun constrainedIsMeteredOrDataSaver() {
        assertTrue(com.nostrvault.service.LowData.isConstrained(metered = true, dataSaverOn = false))
        assertTrue(com.nostrvault.service.LowData.isConstrained(metered = false, dataSaverOn = true))
        assertFalse(com.nostrvault.service.LowData.isConstrained(metered = false, dataSaverOn = false))
        assertTrue(com.nostrvault.service.LowData.isSlow(500))
        assertFalse(com.nostrvault.service.LowData.isSlow(0))
    }
}
