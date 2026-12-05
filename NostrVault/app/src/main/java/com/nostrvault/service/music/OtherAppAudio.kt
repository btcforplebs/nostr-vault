package com.nostrvault.service.music

import android.content.Context
import android.media.AudioManager

/**
 * Whether another app is playing sound right now (Spotify, a podcast app).
 * Asked only when this app's own stream is paused or stopped, so a true
 * answer is someone else's sound. iOS twin: AVAudioSession
 * isOtherAudioPlaying (MusicPlayerService.swift).
 */
object OtherAppAudio {
    @Volatile
    var isPlaying: () -> Boolean = { false }

    fun install(context: Context) {
        val am = context.applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        isPlaying = { am.isMusicActive }
    }
}

/**
 * Coming back to the app, a live stream another app's sound paused carries on
 * only while that other sound has stopped. Over Spotify still playing it stays
 * paused (Logen 2026-12-04, L13): the owner can press play.
 */
object LiveForegroundResume {
    fun shouldPlay(wanted: Boolean, otherAudioPlaying: Boolean): Boolean = wanted && !otherAudioPlaying
}
