package com.nostrvault.service.calls

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Sounds and the foreground service of a call (NIP-AC "Audio and Media"): the phone's ringtone and
 * vibration for an incoming call from someone you follow, a ringback tone while your call rings out,
 * and [CallService] while a call has the microphone. [release] stops all of it, every time.
 *
 * Ringing stays off until the call screens exist ([CallFeature.RINGS]), so a call never rings with
 * nothing on screen to answer it.
 */
@Singleton
class AndroidCallAlerts @Inject constructor(@ApplicationContext private val context: Context) : CallAlerts {
    private var ringtone: Ringtone? = null
    private var tone: ToneGenerator? = null
    private var serviceFor: String? = null

    override fun startRinging(state: CallState.Incoming) {
        if (!CallFeature.RINGS) return
        stopRinging()
        runCatching {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(context, RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            ringtone = RingtoneManager.getRingtone(context, uri)?.apply {
                audioAttributes = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) isLooping = true
                play()
            }
        }.onFailure { Log.w(TAG, "ringtone: ${it.message}") }
        runCatching {
            vibrator()?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 800, 800), 0))
        }
    }

    override fun stopRinging() {
        runCatching { ringtone?.stop() }
        ringtone = null
        runCatching { vibrator()?.cancel() }
    }

    override fun startRingback() {
        stopRingback()
        tone = runCatching { ToneGenerator(AudioManager.STREAM_VOICE_CALL, 80) }.getOrNull()
        runCatching { tone?.startTone(ToneGenerator.TONE_SUP_RINGTONE) }
    }

    override fun stopRingback() {
        runCatching { tone?.stopTone() }
        runCatching { tone?.release() }
        tone = null
    }

    /** Keeps [CallService] up from the moment a call has the microphone (calling, or after Accept). */
    override fun onState(state: CallState) {
        val holdsMic = state is CallState.Offering || state is CallState.Connecting || state is CallState.Connected
        if (!holdsMic || state.callId == serviceFor) return
        serviceFor = state.callId
        CallService.start(
            context,
            title = if (state.type == CallType.VIDEO) "Video call" else "Voice call",
            video = state.type == CallType.VIDEO,
        )
    }

    override fun release() {
        stopRinging()
        stopRingback()
        serviceFor = null
        CallService.stop(context)
    }

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    private companion object {
        const val TAG = "Calls"
    }
}

/** Switches for parts of calls that land in later PRs. */
object CallFeature {
    /** Incoming calls ring (sound + vibration). On with the call screens (D4). */
    const val RINGS = false
}
