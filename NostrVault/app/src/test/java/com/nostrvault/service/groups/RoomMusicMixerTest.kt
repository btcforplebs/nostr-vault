package com.nostrvault.service.groups

import android.media.AudioFormat
import org.junit.Assert.assertEquals
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Room music goes into the mic at [RoomMusicMixer.SONG_GAIN] (about -9 dB), clamped; the voice is left alone. */
class RoomMusicMixerTest {
    private fun mic16(vararg s: Short): ByteBuffer {
        val b = ByteBuffer.allocateDirect(s.size * 2).order(ByteOrder.nativeOrder())
        s.forEach { b.putShort(it) }
        return b.also { it.position(0) }
    }

    @Test fun songIsScaledBySongGain() {
        assertEquals(0.35f, RoomMusicMixer.SONG_GAIN, 0f)
        val m = RoomMusicMixer()
        m.ring.write(floatArrayOf(1f, -0.5f, 0.2f, 0f))
        val mic = mic16(1000, -2000, 3000, 4000)
        val out = m.onBufferRequest(mic, AudioFormat.ENCODING_PCM_16BIT, 1, 48_000, 8, 0L)!!.byteBuffer!!
            .order(ByteOrder.nativeOrder())
        val expect = floatArrayOf(0.35f, -0.175f, 0.07f, 0f).map { (it * 32767f).toInt().toShort() }
        for (i in 0 until 4) assertEquals(expect[i], out.getShort(i * 2))
        // Voice level unchanged: the mic buffer is not scaled.
        assertEquals(1000.toShort(), mic.getShort(0))
        assertEquals(4000.toShort(), mic.getShort(6))
    }

    @Test fun loudSongIsClamped() {
        val m = RoomMusicMixer()
        m.ring.write(floatArrayOf(5f, -5f))
        val out16 = m.onBufferRequest(mic16(0, 0), AudioFormat.ENCODING_PCM_16BIT, 1, 48_000, 4, 0L)!!.byteBuffer!!
            .order(ByteOrder.nativeOrder())
        assertEquals(32767.toShort(), out16.getShort(0))
        assertEquals((-32767).toShort(), out16.getShort(2))

        val f = RoomMusicMixer()
        f.ring.write(floatArrayOf(5f, 0.5f))
        val mic = ByteBuffer.allocateDirect(8).order(ByteOrder.nativeOrder())
        val outF = f.onBufferRequest(mic, AudioFormat.ENCODING_PCM_FLOAT, 1, 48_000, 8, 0L)!!.byteBuffer!!
            .order(ByteOrder.nativeOrder())
        assertEquals(1f, outF.getFloat(0), 0f)
        assertEquals(0.175f, outF.getFloat(4), 1e-6f)
    }
}
