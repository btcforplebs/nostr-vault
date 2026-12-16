package com.nostrvault.service.groups

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.util.Log
import com.nostrvault.BuildConfig
import java.io.File
import java.nio.ByteOrder

/**
 * Decodes the room's song once (MediaExtractor + MediaCodec) on its own thread and sends each chunk two ways: to an
 * AudioTrack so the player hears it (the LiveKit SDK has no local playback for mixed audio), and, folded to mono and
 * resampled to the microphone's rate, into [mixer]'s ring for the room. The speaker's blocking writes pace it in real
 * time. [onEnd] runs on the decoder thread when the song ends or can't be read (true = played to the end).
 */
class RoomMusicDecoder(
    private val file: File?,
    private val url: String?,
    private val mixer: RoomMusicMixer,
    private val onEnd: (finished: Boolean) -> Unit,
) {
    @Volatile private var running = false
    private var thread: Thread? = null

    fun start() {
        if (running) return
        running = true
        thread = Thread({ run() }, "RoomMusic").apply { isDaemon = true; start() }
    }

    /** Stops at once; [onEnd] is not called. */
    fun stop() {
        running = false
        thread?.interrupt()
        thread = null
    }

    private fun run() {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var speaker: AudioTrack? = null
        var finished = false
        try {
            if (file != null) extractor.setDataSource(file.absolutePath) else extractor.setDataSource(url ?: return)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IllegalStateException("no audio track")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val c = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec = c
            c.configure(format, null, null, 0)
            c.start()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var srcRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var srcChannels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var floatPcm = false
            var resampler: RoomMusicPcm.Resampler? = null
            var shorts = ShortArray(0)
            var floats = FloatArray(0)
            while (running) {
                if (!inputDone) {
                    val inIndex = c.dequeueInputBuffer(TIMEOUT_US)
                    if (inIndex >= 0) {
                        val buf = c.getInputBuffer(inIndex)!!
                        val size = extractor.readSampleData(buf, 0)
                        if (size < 0) {
                            c.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            c.queueInputBuffer(inIndex, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIndex = c.dequeueOutputBuffer(info, TIMEOUT_US)
                when {
                    outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val f = c.outputFormat
                        srcRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        srcChannels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        floatPcm = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                        speaker?.release()
                        speaker = null
                        resampler = null
                    }
                    outIndex >= 0 -> {
                        val out = c.getOutputBuffer(outIndex)!!.order(ByteOrder.nativeOrder())
                        out.position(info.offset)
                        out.limit(info.offset + info.size)
                        val count: Int
                        if (floatPcm) {
                            count = info.size / 4
                            if (floats.size < count) floats = FloatArray(count)
                            out.asFloatBuffer().get(floats, 0, count)
                            if (shorts.size < count) shorts = ShortArray(count)
                            for (i in 0 until count) shorts[i] = RoomMusicPcm.toShort(floats[i])
                        } else {
                            count = info.size / 2
                            if (shorts.size < count) shorts = ShortArray(count)
                            out.asShortBuffer().get(shorts, 0, count)
                        }
                        c.releaseOutputBuffer(outIndex, false)
                        if (count > 0) {
                            val rate = mixer.rate
                            val r = resampler?.takeIf { it.from == srcRate && it.to == rate }
                                ?: RoomMusicPcm.Resampler(srcRate, rate).also { resampler = it }
                            mixer.ring.write(r.process(RoomMusicPcm.monoFromShorts(shorts, count, srcChannels)))
                            val s = speaker ?: openSpeaker(srcRate, srcChannels).also { speaker = it }
                            // Blocking: this is what keeps the song in real time.
                            if (s != null) s.write(shorts, 0, count) else Thread.sleep(count * 1000L / srcChannels / srcRate)
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            finished = true
                            break
                        }
                    }
                }
            }
        } catch (_: InterruptedException) {
        } catch (e: Exception) {
            if (BuildConfig.DEBUG) Log.d(TAG, "room music stopped: ${e.message}")
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
            runCatching { speaker?.pause(); speaker?.flush(); speaker?.release() }
        }
        if (running) {
            running = false
            onEnd(finished)
        }
    }

    private fun openSpeaker(rate: Int, channels: Int): AudioTrack? = if (channels > 2) null else runCatching {
        val mask = if (channels >= 2) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
        val min = AudioTrack.getMinBufferSize(rate, mask, AudioFormat.ENCODING_PCM_16BIT)
        AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setChannelMask(mask).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            .setBufferSizeInBytes(min * 2)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
            .also { it.play() }
    }.getOrNull()

    companion object {
        private const val TAG = "RoomMusic"
        private const val TIMEOUT_US = 10_000L
    }
}
