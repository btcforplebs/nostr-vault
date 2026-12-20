package com.nostrvault.ui.screens.compose.meme

/**
 * A GIF decoded into whole frames: each frame is the full picture as it shows
 * on screen at that moment (earlier frames, disposal and transparency already
 * applied), as ARGB pixels. Pure Kotlin so it runs in JVM tests.
 */
class GifFrames(
    val width: Int,
    val height: Int,
    /** ARGB, [width] x [height] each. */
    val frames: List<IntArray>,
    /** How long each frame shows, in milliseconds. */
    val delaysMs: List<Int>,
) {
    val durationMs: Int get() = delaysMs.sum()

    /** The frame showing at [ms] from the start (clamped). */
    fun frameAt(ms: Int): Int {
        var t = 0
        for (i in delaysMs.indices) {
            t += delaysMs[i]
            if (ms < t) return i
        }
        return frames.lastIndex
    }

    /** When frame [index] starts, in milliseconds. */
    fun startOf(index: Int): Int = delaysMs.take(index.coerceIn(0, delaysMs.size)).sum()

    class FormatException(message: String) : Exception(message)

    companion object {
        /**
         * Browsers show a 0 or 1 hundredths delay as 100 ms; so do we, or the
         * meme would play far faster than the GIF it came from.
         */
        const val MIN_DELAY_MS = 20
        const val DEFAULT_DELAY_MS = 100

        fun isGif(bytes: ByteArray): Boolean =
            bytes.size >= 6 && bytes[0] == 'G'.code.toByte() && bytes[1] == 'I'.code.toByte() &&
                bytes[2] == 'F'.code.toByte()

        /**
         * Decodes [bytes], shrinking each frame so its long side is at most
         * [maxSide]. When the frames would pass [maxPixels] in total, every
         * other frame is dropped (its time goes to the frame before), again
         * as often as needed, so a long GIF keeps its whole length and speed.
         */
        fun decode(bytes: ByteArray, maxSide: Int = 4096, maxPixels: Long = 16_000_000L): GifFrames =
            Decoder(bytes, maxSide, maxPixels).run()

        fun delayFromHundredths(h: Int): Int =
            if (h <= 1) DEFAULT_DELAY_MS else maxOf(MIN_DELAY_MS, h * 10)
    }

    private class Decoder(val data: ByteArray, val maxSide: Int, val maxPixels: Long) {
        var pos = 0

        fun u8(): Int {
            if (pos >= data.size) throw FormatException("GIF ends early")
            return data[pos++].toInt() and 0xFF
        }

        fun u16(): Int = u8() or (u8() shl 8)

        fun colorTable(size: Int): IntArray = IntArray(size) {
            val r = u8(); val g = u8(); val b = u8()
            (0xFF shl 24) or (r shl 16) or (g shl 8) or b
        }

        fun skipSubBlocks() {
            while (true) {
                val n = u8()
                if (n == 0) return
                pos += n
            }
        }

        fun run(): GifFrames {
            if (!isGif(data)) throw FormatException("Not a GIF")
            pos = 6
            val width = u16()
            val height = u16()
            // 2048 caps the peak memory (canvas, disposal copy, frames); a bigger GIF opens as a still.
            if (width <= 0 || height <= 0 || width > 2048 || height > 2048) throw FormatException("Bad GIF size")
            val packed = u8()
            u8() // background index: shown as transparent, as browsers do
            u8() // aspect
            val global = if (packed and 0x80 != 0) colorTable(2 shl (packed and 7)) else null

            val frames = ArrayList<IntArray>()
            val delays = ArrayList<Int>()
            var canvas = IntArray(width * height)
            var delay = DEFAULT_DELAY_MS
            var disposal = 0
            var transparent = -1
            val long = maxOf(width, height)
            val scale = if (long > maxSide) maxSide.toFloat() / long else 1f
            val outW = maxOf(1, Math.round(width * scale))
            val outH = maxOf(1, Math.round(height * scale))
            val budget = maxOf(2L, maxPixels / (outW.toLong() * outH)).toInt()
            var step = 1
            var index = 0

            loop@ while (pos < data.size) {
                when (u8()) {
                    0x21 -> {
                        val label = u8()
                        if (label == 0xF9) {
                            u8() // block size (4)
                            val p = u8()
                            delay = delayFromHundredths(u16())
                            val t = u8()
                            u8() // terminator
                            disposal = (p shr 2) and 7
                            transparent = if (p and 1 != 0) t else -1
                        } else {
                            skipSubBlocks()
                        }
                    }
                    0x2C -> {
                        val fx = u16(); val fy = u16(); val fw = u16(); val fh = u16()
                        val fp = u8()
                        val local = if (fp and 0x80 != 0) colorTable(2 shl (fp and 7)) else null
                        val interlaced = fp and 0x40 != 0
                        val table = local ?: global ?: throw FormatException("GIF has no colours")
                        // Anyone can upload a GIF: a frame bigger than the picture is refused
                        // before its pixels are allocated (65535 x 65535 overflowed, Tron #3965).
                        if (fw.toLong() * fh > width.toLong() * height) throw FormatException("Bad GIF frame size")
                        val indices = lzw(fw * fh)
                        val before = if (disposal == 3) canvas.copyOf() else null
                        draw(canvas, width, height, indices, table, transparent, fx, fy, fw, fh, interlaced)
                        if (index % step == 0) {
                            if (frames.size >= budget) {
                                thin(frames, delays)
                                step *= 2
                            }
                        }
                        if (index % step == 0) {
                            frames.add(shrink(canvas, width, height, outW, outH))
                            delays.add(delay)
                        } else {
                            delays[delays.lastIndex] = delays.last() + delay
                        }
                        index++
                        when (disposal) {
                            2 -> clear(canvas, width, height, fx, fy, fw, fh)
                            3 -> canvas = before!!
                        }
                        delay = DEFAULT_DELAY_MS
                        disposal = 0
                        transparent = -1
                    }
                    0x3B -> break@loop
                    else -> break@loop // stray bytes after the last frame: keep what we have
                }
            }
            if (frames.isEmpty()) throw FormatException("GIF has no frames")
            return GifFrames(outW, outH, frames, delays)
        }

        /** Drops every second frame, giving its time to the one before. */
        fun thin(frames: ArrayList<IntArray>, delays: ArrayList<Int>) {
            val keptFrames = ArrayList<IntArray>()
            val keptDelays = ArrayList<Int>()
            for (i in frames.indices) {
                if (i % 2 == 0) { keptFrames.add(frames[i]); keptDelays.add(delays[i]) }
                else keptDelays[keptDelays.lastIndex] = keptDelays.last() + delays[i]
            }
            frames.clear(); frames.addAll(keptFrames)
            delays.clear(); delays.addAll(keptDelays)
        }

        /** [src] scaled to [w] x [h] by averaging the source pixels under each one. */
        fun shrink(src: IntArray, sw: Int, sh: Int, w: Int, h: Int): IntArray {
            if (w == sw && h == sh) return src.copyOf()
            val out = IntArray(w * h)
            for (y in 0 until h) {
                val y0 = y * sh / h
                val y1 = maxOf(y0 + 1, (y + 1) * sh / h)
                for (x in 0 until w) {
                    val x0 = x * sw / w
                    val x1 = maxOf(x0 + 1, (x + 1) * sw / w)
                    var a = 0; var r = 0; var g = 0; var b = 0; var n = 0
                    for (yy in y0 until y1) for (xx in x0 until x1) {
                        val p = src[yy * sw + xx]
                        a += p ushr 24; r += (p shr 16) and 0xFF; g += (p shr 8) and 0xFF; b += p and 0xFF; n++
                    }
                    out[y * w + x] = ((a / n) shl 24) or ((r / n) shl 16) or ((g / n) shl 8) or (b / n)
                }
            }
            return out
        }

        fun clear(canvas: IntArray, w: Int, h: Int, fx: Int, fy: Int, fw: Int, fh: Int) {
            for (y in fy until minOf(h, fy + fh)) for (x in fx until minOf(w, fx + fw)) canvas[y * w + x] = 0
        }

        fun draw(
            canvas: IntArray, w: Int, h: Int, indices: ByteArray, table: IntArray, transparent: Int,
            fx: Int, fy: Int, fw: Int, fh: Int, interlaced: Boolean,
        ) {
            val rows = if (interlaced) interlaceOrder(fh) else IntArray(fh) { it }
            for (i in 0 until fh) {
                val y = fy + rows[i]
                if (y >= h) continue
                for (x in 0 until fw) {
                    val cx = fx + x
                    if (cx >= w) continue
                    val idx = indices[i * fw + x].toInt() and 0xFF
                    if (idx == transparent || idx >= table.size) continue
                    canvas[y * w + cx] = table[idx]
                }
            }
        }

        /** Row [i] of the stored data is picture row `order[i]`. */
        fun interlaceOrder(h: Int): IntArray {
            val order = IntArray(h)
            var i = 0
            for ((start, step) in listOf(0 to 8, 4 to 8, 2 to 4, 1 to 2)) {
                var y = start
                while (y < h) { order[i++] = y; y += step }
            }
            return order
        }

        /** LZW image data into [count] colour indices (missing ones stay 0). */
        fun lzw(count: Int): ByteArray {
            val minCode = u8()
            if (minCode < 2 || minCode > 8) throw FormatException("Bad LZW size")
            val out = ByteArray(count)
            val clear = 1 shl minCode
            val end = clear + 1
            val prefix = ShortArray(4096)
            val suffix = ByteArray(4096)
            val stack = ByteArray(4097)
            var codeSize = minCode + 1
            var mask = (1 shl codeSize) - 1
            var next = clear + 2
            var old = -1
            var first = 0
            var bits = 0
            var datum = 0
            var o = 0
            for (c in 0 until clear) suffix[c] = c.toByte()

            var block = u8()
            outer@ while (block > 0) {
                val blockEnd = pos + block
                if (blockEnd > data.size) throw FormatException("GIF ends early")
                while (pos < blockEnd) {
                    datum = datum or ((data[pos++].toInt() and 0xFF) shl bits)
                    bits += 8
                    while (bits >= codeSize) {
                        var code = datum and mask
                        datum = datum ushr codeSize
                        bits -= codeSize
                        if (code == clear) {
                            codeSize = minCode + 1; mask = (1 shl codeSize) - 1; next = clear + 2; old = -1
                            continue
                        }
                        if (code == end) { pos = blockEnd; skipRest(); break@outer }
                        if (old == -1) {
                            if (code >= clear) continue
                            if (o < count) out[o++] = suffix[code]
                            old = code; first = code
                            continue
                        }
                        val inCode = code
                        var sp = 0
                        if (code >= next) { stack[sp++] = first.toByte(); code = old }
                        while (code >= clear) {
                            if (code >= 4096 || sp >= 4096) throw FormatException("Bad LZW data")
                            stack[sp++] = suffix[code]
                            code = prefix[code].toInt()
                        }
                        first = suffix[code].toInt() and 0xFF
                        stack[sp++] = first.toByte()
                        if (next < 4096) {
                            prefix[next] = old.toShort()
                            suffix[next] = first.toByte()
                            next++
                            if (next and mask == 0 && next < 4096) { codeSize++; mask = (1 shl codeSize) - 1 }
                        }
                        old = inCode
                        while (sp > 0 && o < count) out[o++] = stack[--sp]
                    }
                }
                block = u8()
            }
            return out
        }

        /** After the end code: skip what is left of the image's sub-blocks. */
        fun skipRest() = skipSubBlocks()
    }
}
