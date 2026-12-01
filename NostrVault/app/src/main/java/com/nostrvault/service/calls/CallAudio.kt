package com.nostrvault.service.calls

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.PowerManager
import android.util.Log

/**
 * The phone's audio during a call (NIP-AC "Audio and Media"): communication mode, audio focus, earpiece
 * or speaker, and the proximity lock that turns the screen off at your ear on a voice call. [restore]
 * puts every one of them back, and is safe to call twice.
 */
class CallAudio(private val context: Context) {
    private val am = context.getSystemService(AudioManager::class.java)
    private var focus: AudioFocusRequest? = null
    private var savedMode: Int? = null
    private var savedSpeaker: Boolean? = null
    private var proximity: PowerManager.WakeLock? = null

    @Synchronized
    fun start(video: Boolean) {
        if (savedMode != null) return
        savedMode = am.mode
        @Suppress("DEPRECATION")
        savedSpeaker = am.isSpeakerphoneOn
        runCatching { am.mode = AudioManager.MODE_IN_COMMUNICATION }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                ).build()
            focus = req
            runCatching { am.requestAudioFocus(req) }
        }
        setSpeaker(video) // video: speaker; voice: earpiece
        if (!video) holdProximity()
    }

    @Synchronized
    fun setSpeaker(on: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val want = if (on) AudioDeviceInfo.TYPE_BUILTIN_SPEAKER else AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
            val dev = am.availableCommunicationDevices.firstOrNull { it.type == want }
            if (dev != null) runCatching { am.setCommunicationDevice(dev) } else if (!on) runCatching { am.clearCommunicationDevice() }
        } else {
            @Suppress("DEPRECATION")
            runCatching { am.isSpeakerphoneOn = on }
        }
        if (on) releaseProximity() else if (savedMode != null) holdProximity()
    }

    @Synchronized
    fun restore() {
        releaseProximity()
        val mode = savedMode ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) runCatching { am.clearCommunicationDevice() }
        @Suppress("DEPRECATION")
        savedSpeaker?.let { runCatching { am.isSpeakerphoneOn = it } }
        runCatching { am.mode = mode }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) focus?.let { runCatching { am.abandonAudioFocusRequest(it) } }
        focus = null
        savedMode = null
        savedSpeaker = null
    }

    private fun holdProximity() {
        if (proximity?.isHeld == true) return
        val pm = context.getSystemService(PowerManager::class.java)
        if (!pm.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK)) return
        proximity = pm.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "nostrvault:call").apply {
            setReferenceCounted(false)
            runCatching { acquire(4 * 60 * 60 * 1000L) }.onFailure { Log.w("Calls", "proximity: ${it.message}") }
        }
    }

    private fun releaseProximity() {
        runCatching { proximity?.takeIf { it.isHeld }?.release() }
        proximity = null
    }
}
