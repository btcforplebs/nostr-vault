package com.nostrvault.fips.nearby

import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import com.nostrvault.MainActivity
import com.nostrvault.R
import com.nostrvault.fips.FipsBridge
import com.nostrvault.relay.RelayForegroundService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap

/**
 * Find phones nearby, with no internet (RESEARCH/NV_ANDROID_LOCAL_LINK_PLAN_2026_12_08.md, L2). One foreground
 * service owns every nearby radio ([NearbyLane]) and hands what they find to the mesh engine
 * ([FipsBridge.connectLocal]). Off by default ([NearbyPrefs]); runs only while the mesh runs and never starts it.
 * Only the mesh key is ever advertised: lanes get the engine's npub, never the account key, and no IP goes in an advert.
 * Noise, My Devices and the strangers' door are the engine's, unchanged: a nearby link never skips them.
 */
class NearbyLinkService : Service() {

    /** What Settings → Mesh shows. */
    data class Peer(val npub: String, val lane: NearbyLaneKind, val linked: Boolean)

    enum class State { OFF, WAITING_FOR_MESH, LOOKING }

    data class Snapshot(val state: State = State.OFF, val peers: List<Peer> = emptyList(), val lanes: List<NearbyLaneKind> = emptyList())

    companion object {
        private const val TAG = "NearbyLink"
        private const val NOTIFICATION_ID = 1007
        private const val TICK_MS = 2_000L

        private val _snapshot = MutableStateFlow(Snapshot())
        val snapshot: StateFlow<Snapshot> = _snapshot.asStateFlow()

        /** The radios, in the order they are tried. Each lane PR adds its own here. */
        internal fun lanes(context: Context): List<NearbyLane> = NearbyLanes.all(context)

        /** Called from the screen (switch on) and at app launch. A no-op while the switch is off. */
        fun startIfWanted(context: Context) {
            if (!NearbyPrefs.isEnabled(context)) return
            runCatching { context.startForegroundService(Intent(context, NearbyLinkService::class.java)) }
                .onFailure { Log.w(TAG, "couldn't start: ${it.message}") }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, NearbyLinkService::class.java))
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var loop: Job? = null
    private var lanes: List<NearbyLane> = emptyList()
    private var runningAs: String? = null
    private var runningGeneration = -1L
    private val sightings = ConcurrentHashMap<NearbyLaneKind, List<NearbySighting>>()
    private val dialer = NearbyDialer()
    private val dialing = ConcurrentHashMap.newKeySet<String>()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!NearbyPrefs.isEnabled(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            ServiceCompat.startForeground(
                this, NOTIFICATION_ID, buildNotification(),
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0,
            )
        } catch (e: Exception) {
            // Android 14+: connectedDevice needs one of its permissions first (CHANGE_WIFI_MULTICAST_STATE is ours).
            Log.e(TAG, "startForeground failed: ${e.message}")
            stopSelf()
            return START_NOT_STICKY
        }
        if (loop?.isActive != true) loop = scope.launch { run() }
        return START_STICKY
    }

    private suspend fun run() {
        while (scope.isActive) {
            if (!NearbyPrefs.isEnabled(this)) {
                stopSelf()
                return
            }
            runCatching { step() }.onFailure { Log.w(TAG, "tick: ${it.message}") }
            delay(TICK_MS)
        }
    }

    private fun step() {
        val status = FipsBridge.status()
        val npub = status.npub
        if (!status.running || npub == null) {
            stopLanes()
            _snapshot.value = Snapshot(State.WAITING_FOR_MESH)
            return
        }
        // A new engine (a restart keeps the npub) has a new port: the adverts must carry it.
        val generation = FipsBridge.generation
        if (runningAs != npub || runningGeneration != generation) {
            stopLanes()
            runningGeneration = generation
            val port = FipsBridge.udpPort()
            if (port <= 0) {
                _snapshot.value = Snapshot(State.WAITING_FOR_MESH)
                return
            }
            startLanes(npub, port)
        }
        val seen = sightings.values.flatten()
        val linked = status.peers.toSet()
        lanes.forEach { it.linkedNow(linked) }
        for (d in dialer.due(npub, seen, linked, System.currentTimeMillis())) dial(d)
        val peers = seen.groupBy { it.npub }.map { (p, list) -> Peer(p, list.minOf { it.lane }, p in linked) }.sortedBy { it.npub }
        _snapshot.value = Snapshot(State.LOOKING, peers, lanes.map { it.kind })
    }

    /** Set by [onDestroy]: a tick still blocked in udpPort() must not start lanes nothing will stop. */
    @Volatile private var destroyed = false

    @Synchronized
    private fun startLanes(npub: String, port: Int) {
        if (destroyed) return
        runningAs = npub
        lanes = lanes(this).filter { it.isUsable() }
        for (lane in lanes) {
            runCatching { lane.start(npub, port) { list -> sightings[lane.kind] = list } }
                .onFailure { Log.w(TAG, "${lane.kind} start: ${it.message}") }
        }
        Log.i(TAG, "looking on ${lanes.map { it.kind }} (port $port)")
    }

    @Synchronized
    private fun stopLanes() {
        lanes.forEach { lane -> runCatching { lane.stop() } }
        lanes = emptyList()
        runningAs = null
        sightings.clear()
        dialer.reset()
    }

    /** Off the tick: connectLocal blocks up to 10 s. Never logs the address. */
    private fun dial(d: NearbyDialer.Dial) {
        if (!dialing.add(d.npub)) return
        scope.launch(Dispatchers.IO) {
            try {
                val rc = FipsBridge.connectLocal(d.npub, d.address)
                if (rc != 0) Log.w(TAG, "connect ${d.npub.take(12)} on ${d.lane} failed: $rc")
            } finally {
                dialing.remove(d.npub)
            }
        }
    }

    override fun onDestroy() {
        destroyed = true
        loop?.cancel()
        stopLanes()
        scope.cancel()
        _snapshot.value = Snapshot()
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
        val openApp = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(this, RelayForegroundService.CHANNEL_ID)
            .setContentTitle("Looking for nearby phones")
            .setContentText("Your mesh can reach your phones with no internet.")
            .setSmallIcon(R.drawable.ic_notification)
            .setOngoing(true)
            .setShowWhen(false)
            .setSilent(true)
            .setContentIntent(openApp)
            .build()
    }
}
