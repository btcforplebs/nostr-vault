package com.nostrvault.service.media

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * A real clip, written the way a phone writes a portrait video: landscape frames with a quarter
 * turn in the track. Its dim must come out as shown (HxW), as Apple's MediaDimTests (#3380).
 */
@RunWith(AndroidJUnit4::class)
class MediaDimRotatedClipTest {
    @Test fun portraitClipIsHeightByWidth() {
        val clip = writeClip(width = 320, height = 176, rotation = 90)
        try {
            assertEquals(176 to 320, MediaDim.ofVideo(clip))
            assertEquals("176x320", MediaDim.tag(MediaDim.ofVideo(clip)))
        } finally {
            clip.delete()
        }
    }

    @Test fun unturnedClipKeepsItsSize() {
        val clip = writeClip(width = 320, height = 176, rotation = 0)
        try {
            assertEquals(320 to 176, MediaDim.ofVideo(clip))
        } finally {
            clip.delete()
        }
    }

    @Test fun upsideDownClipKeepsItsSize() {
        val clip = writeClip(width = 320, height = 176, rotation = 180)
        try {
            assertEquals(320 to 176, MediaDim.ofVideo(clip))
        } finally {
            clip.delete()
        }
    }

    /** A few grey H.264 frames of [width] x [height] in an MP4 whose track says [rotation]. */
    private fun writeClip(width: Int, height: Int, rotation: Int): File {
        val out = File.createTempFile("dim_clip_", ".mp4", InstrumentationRegistry.getInstrumentation().targetContext.cacheDir)
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            setInteger(MediaFormat.KEY_BIT_RATE, 200_000)
            setInteger(MediaFormat.KEY_FRAME_RATE, 10)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        val muxer = MediaMuxer(out.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        muxer.setOrientationHint(rotation)
        val frame = ByteArray(width * height * 3 / 2) { 0x80.toByte() }
        val info = MediaCodec.BufferInfo()
        var track = -1
        var fed = 0
        val frames = 5
        var done = false
        try {
            while (!done) {
                if (fed <= frames) {
                    val i = codec.dequeueInputBuffer(10_000)
                    if (i >= 0) {
                        if (fed == frames) {
                            codec.queueInputBuffer(i, 0, 0, fed * 100_000L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        } else {
                            val buf = codec.getInputBuffer(i)!!
                            buf.clear()
                            val n = minOf(frame.size, buf.remaining())
                            buf.put(frame, 0, n)
                            codec.queueInputBuffer(i, 0, n, fed * 100_000L, 0)
                        }
                        fed++
                    }
                }
                val o = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        track = muxer.addTrack(codec.outputFormat)
                        muxer.start()
                    }
                    o >= 0 -> {
                        val data = codec.getOutputBuffer(o)!!
                        if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                        if (info.size > 0 && track >= 0) muxer.writeSampleData(track, data, info)
                        codec.releaseOutputBuffer(o, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) done = true
                    }
                }
            }
        } finally {
            codec.stop()
            codec.release()
            muxer.stop()
            muxer.release()
        }
        return out
    }
}
