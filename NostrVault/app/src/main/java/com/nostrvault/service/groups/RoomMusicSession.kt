package com.nostrvault.service.groups

import android.util.Log
import com.nostrvault.BuildConfig
import io.livekit.android.room.track.LocalAudioTrack
import java.io.File

/** A song picked to play into the room: its title, its now-playing link, and where to read it from. */
data class RoomMusicChoice(
    val title: String,
    /** `nostr:naddr1…` or an https URL for the room's now-playing note; null sends none (a file only on this device). */
    val link: String?,
    /** The file on this device, read first. */
    val file: File?,
    /** Else read from here. */
    val url: String?,
)

/**
 * One song playing into the room through the microphone track ([RoomMusicMixer] + [RoomMusicDecoder]). While it
 * plays, WebRTC's software noise suppression is off on the track: the mixer adds the song before that processing,
 * and suppression treats steady music as noise. Echo cancellation and gain control stay as they were. [stop] puts
 * the track's own options back. Spec: RESEARCH/NV_ROOM_MUSIC_2026_12_16.md, Narrowed scope.
 */
class RoomMusicSession(
    private val track: LocalAudioTrack,
    val choice: RoomMusicChoice,
    micSilenced: Boolean,
    onEnd: (finished: Boolean) -> Unit,
) {
    private val mixer = RoomMusicMixer().also { it.micSilenced = micSilenced }
    private val decoder = RoomMusicDecoder(choice.file, choice.url, mixer, onEnd)
    private val before = track.options
    private var stopped = false

    fun start() {
        track.applyOptions(before.copy(noiseSuppression = false))
            .onFailure { log("noise suppression not turned off: ${it.message}") }
        track.setAudioBufferCallback(mixer)
        decoder.start()
    }

    /** Mute with music on: the voice goes, the song stays (the track stays published). */
    fun setMicSilenced(silenced: Boolean) {
        mixer.micSilenced = silenced
    }

    fun stop() {
        if (stopped) return
        stopped = true
        decoder.stop()
        runCatching { track.setAudioBufferCallback(null) }
        runCatching { track.applyOptions(before) }
        mixer.ring.clear()
    }

    private fun log(msg: String) { if (BuildConfig.DEBUG) Log.d("RoomMusic", msg) }
}
