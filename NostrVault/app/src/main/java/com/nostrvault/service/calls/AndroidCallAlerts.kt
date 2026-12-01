package com.nostrvault.service.calls

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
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
import androidx.core.app.NotificationCompat
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Sounds and the foreground service of a call (NIP-AC "Audio and Media"): the phone's ringtone and
 * vibration for an incoming call from someone you follow, a ringback tone while your call rings out,
 * and [CallService] while a call has the microphone. [release] stops all of it, every time.
 *
 * A ringing call also posts a call notification with a full-screen intent (the incoming call screen,
 * over the lock screen) and Decline; it goes away with the ring.
 */
@Singleton
class AndroidCallAlerts @Inject constructor(
    @ApplicationContext private val context: Context,
    private val nostrService: com.nostrvault.service.NostrService,
) : CallAlerts {
    private var ringtone: Ringtone? = null
    private var tone: ToneGenerator? = null
    private var serviceFor: String? = null

    override fun startRinging(state: CallState.Incoming) {
        stopRinging()
        postIncoming(state)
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
        runCatching { context.getSystemService(NotificationManager::class.java).cancel(INCOMING_ID) }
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

    private fun postIncoming(state: CallState.Incoming) {
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && nm.getNotificationChannel(INCOMING_CHANNEL) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(INCOMING_CHANNEL, "Incoming calls", NotificationManager.IMPORTANCE_HIGH).apply {
                        description = "Calls from people you follow"
                        setSound(null, null) // the ringtone plays itself, and stops with the call
                        enableVibration(false)
                    },
                )
            }
            val name = nostrService.profiles.value[state.peer]?.bestName ?: "Someone you follow"
            val open = PendingIntent.getActivity(
                context, 2,
                Intent(context, com.nostrvault.MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val decline = PendingIntent.getBroadcast(
                context, 3, CallActionReceiver.intent(context, CallActionReceiver.ACTION_DECLINE),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val n = NotificationCompat.Builder(context, INCOMING_CHANNEL)
                .setSmallIcon(com.nostrvault.R.drawable.ic_notification)
                .setContentTitle(name)
                .setContentText(if (state.type == CallType.VIDEO) "Incoming video call" else "Incoming voice call")
                .setCategory(NotificationCompat.CATEGORY_CALL)
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setOngoing(true)
                .setAutoCancel(false)
                .setContentIntent(open)
                .setFullScreenIntent(open, true)
                .addAction(0, "Decline", decline)
                .addAction(0, "Answer", open)
                .build()
            nm.notify(INCOMING_ID, n)
        }.onFailure { Log.w(TAG, "incoming call notification: ${it.message}") }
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
        const val INCOMING_CHANNEL = "calls_incoming"
        const val INCOMING_ID = 7_302
    }
}
