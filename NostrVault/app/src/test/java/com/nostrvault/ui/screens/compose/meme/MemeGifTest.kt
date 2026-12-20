package com.nostrvault.ui.screens.compose.meme

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MemeGifTest {

    private fun frame(w: Int, h: Int, f: (Int, Int) -> Int) = IntArray(w * h) { f(it % w, it / w) or (0xFF shl 24) }

    @Test
    fun `written GIF reads back with the same frames and timing`() {
        val w = 37; val h = 23
        val frames = listOf(
            frame(w, h) { x, _ -> if (x < 18) 0xFFFFFF else 0x000000 },
            frame(w, h) { x, y -> (((x % 12) * 21) shl 16) or (((y % 12) * 21) shl 8) or 0x40 }, // 144 colours: all fit
            frame(w, h) { _, _ -> 0xFF0000 },
        )
        val delays = listOf(70, 1000, 40)
        val bytes = GifWriter.write(w, h, frames, delays)
        val back = GifFrames.decode(bytes)
        assertEquals(w, back.width)
        assertEquals(h, back.height)
        assertEquals(3, back.frames.size)
        assertEquals(delays, back.delaysMs)
        // Black and white are always exact; other colours land within a 5-bit bin.
        assertEquals(0xFFFFFFFF.toInt(), back.frames[0][0])
        assertEquals(0xFF000000.toInt(), back.frames[0][w - 1])
        for (i in frames[1].indices) {
            val a = frames[1][i]; val b = back.frames[1][i]
            for (shift in listOf(16, 8, 0)) {
                val d = Math.abs(((a shr shift) and 0xFF) - ((b shr shift) and 0xFF))
                assertTrue("pixel $i channel $shift off by $d", d <= 8)
            }
        }
    }

    @Test
    fun `big noisy frame round-trips through the LZW table reset`() {
        val w = 300; val h = 200
        val rnd = java.util.Random(7)
        // 256 exact colours on bin centres so every pixel must come back exactly.
        val palette = IntArray(256) { i -> ((i % 32) * 8 + 4 shl 16) or ((i / 32) * 8 + 4 shl 8) or 0x84 }
        palette[0] = 0x000000; palette[1] = 0xFFFFFF
        val pixels = IntArray(w * h) { palette[rnd.nextInt(256)] or (0xFF shl 24) }
        val back = GifFrames.decode(GifWriter.write(w, h, listOf(pixels), listOf(100)))
        assertTrue(pixels.contentEquals(back.frames[0]))
    }

    @Test
    fun `odd delays keep the total length`() {
        val w = 4; val h = 4
        val frames = List(10) { frame(w, h) { _, _ -> 0x123456 } }
        val delays = List(10) { 33 }
        val back = GifFrames.decode(GifWriter.write(w, h, frames, delays))
        assertEquals(330, back.durationMs)
    }

    @Test
    fun `decode shrinks to max side and thins long GIFs keeping their length`() {
        val w = 100; val h = 50
        val frames = List(40) { n -> frame(w, h) { _, _ -> (n * 6) shl 16 } }
        val delays = List(40) { 50 }
        val bytes = GifWriter.write(w, h, frames, delays)
        val back = GifFrames.decode(bytes, maxSide = 50, maxPixels = 50L * 25 * 10)
        assertEquals(50, back.width)
        assertEquals(25, back.height)
        assertTrue(back.frames.size <= 10)
        assertEquals(2000, back.durationMs)
    }

    @Test
    fun `tiny delays play at browser speed`() {
        assertEquals(100, GifFrames.delayFromHundredths(0))
        assertEquals(100, GifFrames.delayFromHundredths(1))
        assertEquals(20, GifFrames.delayFromHundredths(2))
        assertEquals(500, GifFrames.delayFromHundredths(50))
    }

    @Test
    fun `frameAt follows delays`() {
        val g = GifFrames(1, 1, List(3) { IntArray(1) }, listOf(100, 200, 300))
        assertEquals(0, g.frameAt(0)); assertEquals(0, g.frameAt(99))
        assertEquals(1, g.frameAt(100)); assertEquals(2, g.frameAt(300)); assertEquals(2, g.frameAt(9999))
        assertEquals(300, g.startOf(2))
    }

    @Test
    fun `text box ranges stay ordered and visible`() {
        val b = MemeTextBox(cx = 0.5f, cy = 0.5f).withRange(0.8f, 0.2f)
        assertEquals(0.2f, b.showFrom, 1e-6f); assertEquals(0.8f, b.showTo, 1e-6f)
        assertTrue(b.showsAt(0.5f)); assertFalse(b.showsAt(0.9f))
        val same = b.withRange(1f, 1f)
        assertTrue(same.showTo - same.showFrom >= MemeTextBox.MIN_SPAN - 1e-6f)
        val big = b.scaled(10f, b)
        assertEquals(MemeTextBox.MAX_WIDTH, big.width, 1e-6f)
        assertEquals(1f, b.movedTo(3f, -1f).cx, 1e-6f)
    }

    @Test
    fun `imgflip list keeps only https imgflip images and filters by every word`() {
        val body = """{"success":true,"data":{"memes":[
            {"id":"1","name":"Drake Hotline Bling","url":"https://i.imgflip.com/30b1gx.jpg","width":1200,"height":1200,"box_count":2},
            {"id":"2","name":"Distracted Boyfriend","url":"http://i.imgflip.com/1ur9b0.jpg","width":1200,"height":800,"box_count":3},
            {"id":"3","name":"Evil","url":"https://evil.example/imgflip.com.jpg","width":10,"height":10},
            {"id":"4","name":"Two Buttons","url":"https://i.imgflip.com/1g8my4.jpg","width":600,"height":908,"box_count":3}
        ]}}"""
        val list = ImgflipTemplates.decode(body)
        assertEquals(listOf("imgflip:1", "imgflip:4"), list.map { it.id })
        assertEquals(listOf("imgflip:1"), ImgflipTemplates.filter(list, " drake  BLING ").map { it.id })
        assertEquals(2, ImgflipTemplates.filter(list, "").size)
    }

    @Test
    fun `a frame bigger than the picture is refused before allocating`() {
        val ok = GifWriter.write(4, 4, listOf(IntArray(16) { 0xFF000000.toInt() }), listOf(100))
        // Image descriptor starts after the GCE; set its width/height to 65535.
        val at = ok.indexOfFirst { it == 0x2C.toByte() }
        val bad = ok.copyOf()
        for (k in 5..8) bad[at + k] = 0xFF.toByte()
        try {
            GifFrames.decode(bad)
            org.junit.Assert.fail("expected FormatException")
        } catch (e: GifFrames.FormatException) {
            assertTrue(e.message!!.contains("frame size"))
        }
    }
}
