package com.nostrvault.service.calls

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
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.nostrvault.MainActivity
import com.nostrvault.R
import dagger.hilt.android.AndroidEntryPoint
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * The foreground service of a call in progress (NIP-AC "Platform Integration"): keeps the microphone,
 * and the camera on a video call, while the app is in the background, with an ongoing notification
 * that has Hang up. Started once a call has a microphone (calling, or after Accept), stopped by every
 * release ([AndroidCallAlerts.release]). A ringing call has no service: nothing is recorded before
 * Accept.
 */
@AndroidEntryPoint
class CallService : Service() {
    @Inject lateinit var controller: CallController
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_HANGUP -> {
                scope.launch { controller.hangup() }
                return START_NOT_STICKY
            }
        }
        val video = intent?.getBooleanExtra(EXTRA_VIDEO, false) == true
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: getString(R.string.app_name)
        if (!has(this, Manifest.permission.RECORD_AUDIO)) {
            // A microphone service without the permission throws on Android 14+.
            Log.w(TAG, "no microphone permission: call service not started")
            stopNow()
            return START_NOT_STICKY
        }
        var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        if (video && has(this, Manifest.permission.CAMERA)) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(title), type)
        } catch (e: Exception) {
            Log.w(TAG, "call service could not start: ${e.message}")
            stopNow()
        }
        return START_NOT_STICKY
    }

    private fun stopNow() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun notification(title: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val hangup = PendingIntent.getService(
            this, 1, Intent(this, CallService::class.java).setAction(ACTION_HANGUP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText("Call in progress")
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(0, "Hang up", hangup)
            .build()
    }

    override fun onDestroy() {
        super.onDestroy()
        scope.coroutineContext[kotlinx.coroutines.Job]?.cancel()
    }

    companion object {
        private const val TAG = "Calls"
        const val CHANNEL_ID = "calls_ongoing"
        private const val NOTIFICATION_ID = 7_301
        private const val ACTION_HANGUP = "com.nostrvault.calls.HANGUP"
        private const val EXTRA_VIDEO = "video"
        private const val EXTRA_TITLE = "title"

        fun has(context: Context, permission: String) =
            ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

        fun start(context: Context, title: String, video: Boolean) {
            if (!has(context, Manifest.permission.RECORD_AUDIO)) return
            ensureChannel(context)
            val i = Intent(context, CallService::class.java).putExtra(EXTRA_TITLE, title).putExtra(EXTRA_VIDEO, video)
            runCatching { ContextCompat.startForegroundService(context, i) }
                .onFailure { Log.w(TAG, "call service start refused: ${it.message}") }
        }

        /** Part of every release. Uses stopService, so it never starts the service just to stop it. */
        fun stop(context: Context) {
            runCatching { context.stopService(Intent(context, CallService::class.java)) }
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = context.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL_ID) != null) return
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Calls in progress", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while a call is going"
                    setShowBadge(false)
                },
            )
        }
    }
}
