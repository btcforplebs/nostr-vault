package com.nostrvault.service.groups

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.nostrvault.MainActivity
import com.nostrvault.R

/**
 * The foreground service of a group voice room (group audio G4): while in a
 * room, keeps the microphone (type `microphone`) going with the app in the
 * background, or only the audio (type `mediaPlayback`) when listening without
 * the microphone permission. An ongoing notification has Leave. Started by
 * [GroupVoiceService] once connected, stopped by every leave.
 */
class GroupVoiceForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Voice room"
        val wantsMic = intent?.getBooleanExtra(EXTRA_MIC, false) == true
        // A microphone service without the permission throws on Android 14+.
        val type = if (wantsMic && hasMic(this)) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        else ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(title), type)
        } catch (e: Exception) {
            Log.w(TAG, "voice room service could not start: ${e.message}")
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun notification(title: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val leave = PendingIntent.getBroadcast(
            this, 1, Intent(this, GroupVoiceLeaveReceiver::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText("You're in the voice room")
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(0, "Leave", leave)
            .build()
    }

    companion object {
        private const val TAG = "GroupVoice"
        const val CHANNEL_ID = "group_voice_room"
        private const val NOTIFICATION_ID = 7_302
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_MIC = "mic"

        fun hasMic(context: Context) =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

        fun start(context: Context, title: String, microphone: Boolean) {
            ensureChannel(context)
            val i = Intent(context, GroupVoiceForegroundService::class.java)
                .putExtra(EXTRA_TITLE, title).putExtra(EXTRA_MIC, microphone)
            runCatching { ContextCompat.startForegroundService(context, i) }
                .onFailure { Log.w(TAG, "voice room service start refused: ${it.message}") }
        }

        /** Part of every leave. stopService never starts the service just to stop it. */
        fun stop(context: Context) {
            runCatching { context.stopService(Intent(context, GroupVoiceForegroundService::class.java)) }
        }

        private fun ensureChannel(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            if (nm.getNotificationChannel(CHANNEL_ID) != null) return
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Voice rooms", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while you're in a group voice room"
                    setShowBadge(false)
                },
            )
        }
    }
}
