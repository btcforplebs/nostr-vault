package com.nostrvault.ui.components

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** A photo, GIF or video never changes its row's height on screen (Logen 12-22). iOS: MediaShapesTests. */
class HeldMediaBoxTest {
    private val url = "https://example.com/a.jpg"
    private val clip = "https://example.com/a.mp4"
    private fun dim(u: String, dim: String) = listOf(listOf("imeta", "url $u", "dim $dim"))

    @Before fun reset() = MediaAspectCache.clear()
    @After fun done() = MediaAspectCache.clear()

    @Test fun `a known shape is the box`() {
        val box = HeldMediaBox(0.5f)
        assertEquals(0.5f, box.ratio, 0f)
        assertFalse(box.guessed)
    }

    @Test fun `an unknown or impossible shape is a 4 to 3 box`() {
        for (r in listOf(null, 0f, -1f, Float.NaN, Float.POSITIVE_INFINITY, 100_000f, 40f, 0.001f)) {
            assertEquals("$r", 4f / 3f, HeldMediaBox(r).ratio, 0f)
            assertTrue("$r", HeldMediaBox(r).guessed)
        }
        for (r in listOf(0.05f, 9f / 16f, 4f, 10f)) assertEquals(r, HeldMediaBox(r).ratio, 0f)
    }

    @Test fun `an impossible published size counts as unknown`() {
        for (d in listOf("100000x1", "1x100000", "0x5")) assertNull(d, knownAspectRatio(dim(url, d), url))
        MediaAspectCache.put(url, 100_000f)
        assertNull(MediaAspectCache.get(url))
    }

    @Test fun `the picture's own shape beats a wrong published one the next time`() {
        val tags = dim(url, "4000x3000")
        assertEquals(4f / 3f, knownAspectRatio(tags, url)!!, 1e-4f)
        learnMediaShape(imetaAspectRatio(tags, url), url, shown = url, ratio = 0.75f)
        assertEquals(0.75f, knownAspectRatio(tags, url)!!, 1e-4f)
    }

    @Test fun `a cut small copy says nothing about the photo`() {
        learnMediaShape(null, url, shown = "https://example.com/small.jpg", ratio = 1f)
        assertNull(MediaAspectCache.get(url))
    }

    @Test fun `a poster only turns a clip's published shape, and never replaces the clip's own`() {
        val poster = "https://example.com/poster.jpg"
        learnMediaShape(16f / 9f, clip, shown = poster, ratio = 3f / 2f)
        assertEquals(16f / 9f, MediaAspectCache.get(clip)!!, 1e-4f)
        MediaAspectCache.clear()
        learnMediaShape(16f / 9f, clip, shown = poster, ratio = 9f / 16f)
        assertEquals(9f / 16f, MediaAspectCache.get(clip)!!, 1e-4f)
        learnMediaShape(16f / 9f, clip, shown = clip, ratio = 0.5f)
        learnMediaShape(16f / 9f, clip, shown = poster, ratio = 9f / 16f)
        assertEquals(0.5f, MediaAspectCache.get(clip)!!, 1e-4f)
    }

    @Test fun `a picture is fitted whole inside its box`() {
        fun fit(ratio: Float?, box: Float = 4f / 3f) = HeldMediaBox(box).pictureSize(400f, 400f / box, ratio)
        assertEquals(400f to 300f, fit(null))
        assertEquals(225f to 300f, fit(0.75f))
        assertEquals(400f to 100f, fit(4f))
        // A pixel of rounding keeps the whole box.
        assertEquals(400f to 300f, fit(1.34f))
    }
}
