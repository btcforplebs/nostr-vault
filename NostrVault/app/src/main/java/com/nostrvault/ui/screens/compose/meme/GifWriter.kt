package com.nostrvault.ui.screens.compose.meme

import java.io.ByteArrayOutputStream

/**
 * Writes an animated GIF from whole ARGB frames, each with its own delay, so
 * the meme plays at the speed of the GIF it came from. Each frame gets its own
 * 256-colour table: the most used colours (at 5 bits a channel), always with
 * pure white and black so the lettering stays crisp. Loops forever. Pure
 * Kotlin so it runs in JVM tests.
 */
object GifWriter {

    fun write(width: Int, height: Int, frames: List<IntArray>, delaysMs: List<Int>): ByteArray {
        require(frames.size == delaysMs.size)
        return write(width, height, delaysMs) { frames[it] }
    }

    /**
     * The same, asking [frame] for each frame's pixels in turn, so only one
     * finished frame is held at a time.
     */
    fun write(width: Int, height: Int, delaysMs: List<Int>, frame: (Int) -> IntArray): ByteArray {
        require(delaysMs.isNotEmpty())
        val out = ByteArrayOutputStream(width * height * delaysMs.size / 3 + 1024)
        out.write("GIF89a".toByteArray(Charsets.US_ASCII))
        u16(out, width); u16(out, height)
        out.write(0x00) // no global table: each frame brings its own
        out.write(0); out.write(0)
        // NETSCAPE2.0: loop forever.
        out.write(byteArrayOf(0x21, 0xFF.toByte(), 0x0B))
        out.write("NETSCAPE2.0".toByteArray(Charsets.US_ASCII))
        out.write(byteArrayOf(3, 1, 0, 0, 0))

        var carry = 0
        for (i in delaysMs.indices) {
            // GIF delays are hundredths; carry the rounding so the length stays right.
            val wantMs = delaysMs[i] + carry
            val hundredths = maxOf(2, Math.round(wantMs / 10.0).toInt())
            carry = wantMs - hundredths * 10
            val (palette, indices) = quantize(frame(i))
            out.write(byteArrayOf(0x21, 0xF9.toByte(), 4, 0x04 /* dispose: leave */))
            u16(out, hundredths)
            out.write(0); out.write(0)
            out.write(0x2C)
            u16(out, 0); u16(out, 0); u16(out, width); u16(out, height)
            out.write(0x80 or 7) // local table, 256 entries
            for (c in 0 until 256) {
                val rgb = if (c < palette.size) palette[c] else 0
                out.write((rgb shr 16) and 0xFF); out.write((rgb shr 8) and 0xFF); out.write(rgb and 0xFF)
            }
            lzw(out, indices)
        }
        out.write(0x3B)
        return out.toByteArray()
    }

    private fun u16(out: ByteArrayOutputStream, v: Int) {
        out.write(v and 0xFF); out.write((v shr 8) and 0xFF)
    }

    private fun key(argb: Int): Int =
        ((argb shr 19) and 0x1F shl 10) or ((argb shr 11) and 0x1F shl 5) or ((argb shr 3) and 0x1F)

    /**
     * A palette of at most 256 RGB colours for [pixels], and each pixel's
     * index in it. Transparent pixels are drawn black (a meme has no holes).
     */
    internal fun quantize(pixels: IntArray): Pair<IntArray, ByteArray> {
        val counts = IntArray(32768)
        for (p in pixels) counts[key(opaque(p))]++
        val white = key(0xFFFFFF)
        val black = key(0)
        val used = (0 until 32768).filter { counts[it] > 0 && it != white && it != black }
            .sortedByDescending { counts[it] }
            .take(254)
        val palette = IntArray(used.size + 2)
        palette[0] = 0x000000
        palette[1] = 0xFFFFFF
        // A bin's colour is the middle of the bin.
        used.forEachIndexed { i, k ->
            val r = ((k shr 10) and 0x1F) * 8 + 4
            val g = ((k shr 5) and 0x1F) * 8 + 4
            val b = (k and 0x1F) * 8 + 4
            palette[i + 2] = (r shl 16) or (g shl 8) or b
        }
        val lookup = IntArray(32768) { -1 }
        lookup[black] = 0
        lookup[white] = 1
        used.forEachIndexed { i, k -> lookup[k] = i + 2 }
        val indices = ByteArray(pixels.size)
        for (i in pixels.indices) {
            val k = key(opaque(pixels[i]))
            var idx = lookup[k]
            if (idx < 0) {
                idx = nearest(palette, k)
                lookup[k] = idx
            }
            indices[i] = idx.toByte()
        }
        return palette to indices
    }

    private fun opaque(p: Int): Int = if ((p ushr 24) < 128) 0 else p and 0xFFFFFF

    private fun nearest(palette: IntArray, k: Int): Int {
        val r = ((k shr 10) and 0x1F) * 8 + 4
        val g = ((k shr 5) and 0x1F) * 8 + 4
        val b = (k and 0x1F) * 8 + 4
        var best = 0
        var bestD = Int.MAX_VALUE
        for (i in palette.indices) {
            val c = palette[i]
            val dr = ((c shr 16) and 0xFF) - r
            val dg = ((c shr 8) and 0xFF) - g
            val db = (c and 0xFF) - b
            val d = 3 * dr * dr + 4 * dg * dg + 2 * db * db
            if (d < bestD) { bestD = d; best = i }
        }
        return best
    }

    /** GIF LZW at 8 bits, in sub-blocks of up to 255 bytes. */
    private fun lzw(out: ByteArrayOutputStream, indices: ByteArray) {
        val minCode = 8
        out.write(minCode)
        val clear = 1 shl minCode
        val end = clear + 1
        val blocks = BlockWriter(out)
        // Dictionary: (prefix code << 8 | byte) -> code.
        val table = HashMap<Int, Int>(8192)
        var codeSize = minCode + 1
        var next = clear + 2
        blocks.bits(clear, codeSize)
        if (indices.isEmpty()) {
            blocks.bits(end, codeSize); blocks.finish(); return
        }
        var prefix = indices[0].toInt() and 0xFF
        for (i in 1 until indices.size) {
            val c = indices[i].toInt() and 0xFF
            val k = (prefix shl 8) or c
            val found = table[k]
            if (found != null) { prefix = found; continue }
            blocks.bits(prefix, codeSize)
            if (next < 4096) {
                table[k] = next++
                if (next > (1 shl codeSize) && codeSize < 12) codeSize++
            } else {
                blocks.bits(clear, codeSize)
                table.clear()
                codeSize = minCode + 1
                next = clear + 2
            }
            prefix = c
        }
        blocks.bits(prefix, codeSize)
        // The reader adds one more entry on that last code and may widen.
        if (next >= (1 shl codeSize) && codeSize < 12) codeSize++
        blocks.bits(end, codeSize)
        blocks.finish()
    }

    private class BlockWriter(val out: ByteArrayOutputStream) {
        val buf = ByteArray(255)
        var n = 0
        var acc = 0
        var accBits = 0

        fun bits(code: Int, size: Int) {
            acc = acc or (code shl accBits)
            accBits += size
            while (accBits >= 8) { byte(acc and 0xFF); acc = acc ushr 8; accBits -= 8 }
        }

        fun byte(b: Int) {
            buf[n++] = b.toByte()
            if (n == 255) flush()
        }

        fun flush() {
            if (n == 0) return
            out.write(n); out.write(buf, 0, n); n = 0
        }

        fun finish() {
            if (accBits > 0) { byte(acc and 0xFF); acc = 0; accBits = 0 }
            flush()
            out.write(0)
        }
    }
}
