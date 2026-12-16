package com.nostrvault.service.music

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.widget.Toast

/**
 * Nothing of NV's player plays into a live voice room (room music, RESEARCH/NV_ROOM_MUSIC_2026_12_16.md): while
 * [callIsActive] a song still loads, paused, and Play says why. [LiveSafePlayer] refuses play for every controller
 * (the app, the notification, the lock screen). Set by GroupVoiceService on join and leave. Apple twin:
 * AudioSessionManager.callIsActive + MusicPlayerService.startPlayback.
 */
object RoomAudioGuard {
    @Volatile var callIsActive: Boolean = false
        private set

    private var appContext: Context? = null
    private val main = Handler(Looper.getMainLooper())
    private var lastToldMs = 0L

    fun install(context: Context) {
        appContext = context.applicationContext
    }

    /** A room was joined (true) or left (false). */
    fun setCallActive(active: Boolean) {
        callIsActive = active
    }

    /** Play was refused: say so, once every few seconds. */
    fun refused() {
        main.post {
            val now = System.currentTimeMillis()
            if (now - lastToldMs < TOLD_EVERY_MS) return@post
            lastToldMs = now
            appContext?.let { Toast.makeText(it, MESSAGE, Toast.LENGTH_SHORT).show() }
        }
    }

    const val MESSAGE = "Plays after you leave the voice room"
    private const val TOLD_EVERY_MS = 3_000L
}
