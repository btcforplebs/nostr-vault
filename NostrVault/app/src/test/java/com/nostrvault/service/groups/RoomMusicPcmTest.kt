package com.nostrvault.service.groups

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin

/** Room music's sample work: mono fold, seamless resampling, the ring the microphone reads. */
class RoomMusicPcmTest {
    @Test fun stereoFoldsToMono() {
        val m = RoomMusicPcm.monoFromShorts(shortArrayOf(16384, 0, -32768, -32768), 4, 2)
        assertArrayEquals(floatArrayOf(0.25f, -1f), m, 1e-4f)
        assertArrayEquals(floatArrayOf(0.5f), RoomMusicPcm.monoFromFloats(floatArrayOf(1f, 0f), 2, 2), 1e-6f)
    }

    @Test fun resampleKeepsLengthAndHasNoSeam() {
        val from = 44_100
        val to = 48_000
        val total = from // one second
        val tone = FloatArray(total) { sin(2 * PI * 440 * it / from).toFloat() }
        val r = RoomMusicPcm.Resampler(from, to)
        // Fed in odd-sized chunks, as a decoder gives them.
        val out = ArrayList<Float>()
        var i = 0
        val sizes = intArrayOf(1024, 777, 4096, 13)
        var k = 0
        while (i < total) {
            val n = minOf(sizes[k++ % sizes.size], total - i)
            out.addAll(r.process(tone.copyOfRange(i, i + n)).toList())
            i += n
        }
        assertEquals(to.toDouble(), out.size.toDouble(), 3.0)
        // Every output sample matches the true tone at its time: no jump at a chunk boundary.
        var worst = 0.0
        for (j in 0 until out.size - 2) {
            val want = sin(2 * PI * 440 * j / to)
            worst = maxOf(worst, abs(out[j] - want))
        }
        assertEquals(0.0, worst, 0.01)
    }

    @Test fun sameRatePassesThrough() {
        val x = floatArrayOf(0.1f, 0.2f)
        assertArrayEquals(x, RoomMusicPcm.Resampler(48_000, 48_000).process(x), 0f)
    }

    @Test fun ringDropsOldestAndPadsWithSilence() {
        val ring = RoomMusicPcm.Ring(4)
        ring.write(floatArrayOf(1f, 2f, 3f, 4f, 5f, 6f))
        val dst = FloatArray(6)
        assertEquals(4, ring.read(dst, 6))
        assertArrayEquals(floatArrayOf(3f, 4f, 5f, 6f, 0f, 0f), dst, 0f)
        ring.write(floatArrayOf(7f, 8f, 9f))
        ring.trimTo(1)
        assertEquals(1, ring.read(dst, 2))
        assertEquals(9f, dst[0])
    }

    @Test fun shortsClamp() {
        assertEquals(32767.toShort(), RoomMusicPcm.toShort(2f))
        assertEquals((-32767).toShort(), RoomMusicPcm.toShort(-2f))
    }
}
