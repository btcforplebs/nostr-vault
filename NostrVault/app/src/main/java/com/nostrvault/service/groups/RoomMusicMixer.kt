package com.nostrvault.service.groups

import android.media.AudioFormat
import io.livekit.android.audio.MixerAudioBufferCallback
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Adds the room's song to the microphone's own samples (livekit-android MixerAudioBufferCallback, SDK 2.31.0), so
 * the music goes out on the one microphone track: no second track, and the player's face lights up as they "talk".
 * [RoomMusicDecoder] writes mono samples at [rate] into [ring]; each microphone buffer takes what it needs.
 * While [micSilenced] (the player pressed Mute with music on) the voice is zeroed first, so only the song goes out.
 * Runs on WebRTC's audio thread. Spec: RESEARCH/NV_ROOM_MUSIC_2026_12_16.md, Narrowed scope.
 */
class RoomMusicMixer : MixerAudioBufferCallback() {
    /** About 1 s at 48 kHz: the decoder is never further ahead than [MAX_AHEAD_MS]. */
    val ring = RoomMusicPcm.Ring(48_000)

    /** The microphone's sample rate, learned from the first buffer; the decoder resamples to it. */
    @Volatile var rate: Int = 48_000
        private set

    @Volatile var micSilenced: Boolean = false

    /** The song's level under the voice; the voice itself is never scaled. */
    @Volatile var gain: Float = SONG_GAIN

    private var scratch = FloatArray(0)
    private var out: ByteBuffer = ByteBuffer.allocateDirect(0)

    override fun onBufferRequest(
        originalBuffer: ByteBuffer,
        audioFormat: Int,
        channelCount: Int,
        sampleRate: Int,
        bytesRead: Int,
        captureTimeNs: Long,
    ): BufferResponse? {
        if (sampleRate > 0) rate = sampleRate
        val bytesPerSample = when (audioFormat) {
            AudioFormat.ENCODING_PCM_FLOAT -> 4
            AudioFormat.ENCODING_PCM_16BIT, AudioFormat.ENCODING_DEFAULT -> 2
            else -> return null
        }
        if (micSilenced) {
            for (i in 0 until bytesRead) originalBuffer.put(i, 0.toByte())
        }
        val channels = channelCount.coerceAtLeast(1)
        val frames = bytesRead / bytesPerSample / channels
        if (frames <= 0) return null
        if (scratch.size < frames) scratch = FloatArray(frames)
        // The speaker and the microphone run on two clocks: never let the song lag far behind the voice.
        ring.trimTo(rate * MAX_AHEAD_MS / 1000)
        ring.read(scratch, frames)
        // The mixer adds min(capacity) samples: this buffer is exactly the microphone buffer's size.
        if (out.capacity() != bytesRead) out = ByteBuffer.allocateDirect(bytesRead).order(ByteOrder.nativeOrder())
        out.order(ByteOrder.nativeOrder()).clear()
        val g = gain
        for (f in 0 until frames) {
            // Clamped here (toShort / coerceIn); LiveKit clamps the song + voice sum again when it mixes.
            val v = (scratch[f] * g).coerceIn(-1f, 1f)
            for (c in 0 until channels) {
                if (bytesPerSample == 2) out.putShort(RoomMusicPcm.toShort(v)) else out.putFloat(v.coerceIn(-1f, 1f))
            }
        }
        out.position(0)
        return BufferResponse(out)
    }

    companion object {
        /** Song level in the mic mix: 0.35 is about -9 dB. Same value on Apple (Tidy) and web (Tara). */
        const val SONG_GAIN = 0.35f

        /** How far ahead of the microphone the song may run before the oldest samples are dropped. */
        const val MAX_AHEAD_MS = 300
    }
}
