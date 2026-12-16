package com.nostrvault.service.groups

/**
 * The sample work behind room music ([RoomMusicMixer]): the decoded song is folded to mono, resampled to the
 * microphone's rate and kept in a short ring the microphone callback reads from. Pure, so JVM tests cover it.
 */
object RoomMusicPcm {
    /** Interleaved 16-bit [pcm] of [channels] channels ([count] samples) as mono floats in -1..1. */
    fun monoFromShorts(pcm: ShortArray, count: Int, channels: Int): FloatArray {
        val ch = channels.coerceAtLeast(1)
        val frames = count / ch
        val out = FloatArray(frames)
        for (f in 0 until frames) {
            var sum = 0f
            for (c in 0 until ch) sum += pcm[f * ch + c] / 32768f
            out[f] = sum / ch
        }
        return out
    }

    /** Interleaved float [pcm] of [channels] channels ([count] samples) as mono. */
    fun monoFromFloats(pcm: FloatArray, count: Int, channels: Int): FloatArray {
        val ch = channels.coerceAtLeast(1)
        val frames = count / ch
        val out = FloatArray(frames)
        for (f in 0 until frames) {
            var sum = 0f
            for (c in 0 until ch) sum += pcm[f * ch + c]
            out[f] = sum / ch
        }
        return out
    }

    /**
     * Linear resampling from [from] Hz to [to] Hz, chunk by chunk with no seam: the last input sample and the read
     * position carry over to the next [process].
     */
    class Resampler(val from: Int, val to: Int) {
        private val step = from.toDouble() / to
        /** Where the next output sample sits, in input samples, counted from [last] (-1 = before the chunk). */
        private var pos = 0.0
        private var last = 0f
        private var primed = false

        fun process(input: FloatArray): FloatArray {
            if (input.isEmpty()) return input
            if (from == to) return input
            val out = ArrayList<Float>((input.size * to / from) + 2)
            // Index -1 is the previous chunk's last sample, so a chunk boundary is interpolated too.
            if (!primed) { last = input[0]; primed = true; pos = 0.0 }
            fun at(i: Int): Float = if (i < 0) last else input[i]
            var p = pos
            while (p <= input.size - 1) {
                val i = kotlin.math.floor(p).toInt()
                val frac = (p - i).toFloat()
                val a = at(i)
                val b = if (i + 1 <= input.size - 1) at(i + 1) else a
                out.add(a + (b - a) * frac)
                p += step
            }
            // Next chunk: its index 0 follows this chunk's last (which becomes index -1).
            pos = p - input.size
            last = input[input.size - 1]
            return out.toFloatArray()
        }
    }

    /** A single-reader, single-writer ring of mono samples; writing past [capacity] drops the oldest. */
    class Ring(val capacity: Int) {
        private val buf = FloatArray(capacity)
        private var start = 0
        private var size = 0

        @Synchronized fun available(): Int = size

        @Synchronized fun write(samples: FloatArray) {
            for (s in samples) {
                if (size == capacity) { start = (start + 1) % capacity; size-- }
                buf[(start + size) % capacity] = s
                size++
            }
        }

        /** Reads up to [n] samples into [dst]; the rest of [dst] (to [n]) is silence. -> how many were real. */
        @Synchronized fun read(dst: FloatArray, n: Int): Int {
            val got = minOf(n, size)
            for (i in 0 until got) dst[i] = buf[(start + i) % capacity]
            for (i in got until n) dst[i] = 0f
            start = (start + got) % capacity
            size -= got
            return got
        }

        /** Drops the oldest so at most [keep] are left (the mic's clock and the speaker's drift apart). */
        @Synchronized fun trimTo(keep: Int) {
            if (size <= keep) return
            val drop = size - keep
            start = (start + drop) % capacity
            size = keep
        }

        @Synchronized fun clear() { start = 0; size = 0 }
    }

    /** 16-bit sample of [v] (clamped). */
    fun toShort(v: Float): Short = (v.coerceIn(-1f, 1f) * 32767f).toInt().toShort()
}
