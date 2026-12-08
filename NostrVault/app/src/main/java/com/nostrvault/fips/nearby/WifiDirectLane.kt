package com.nostrvault.fips.nearby

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pGroup
import android.net.wifi.p2p.WifiP2pInfo
import android.net.wifi.p2p.WifiP2pManager
import android.net.wifi.p2p.nsd.WifiP2pDnsSdServiceInfo
import android.net.wifi.p2p.nsd.WifiP2pDnsSdServiceRequest
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import androidx.core.content.ContextCompat
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Wi-Fi Direct lane (plan L3): two Android phones with no shared network at all. Each advertises `_fips._udp` over
 * Wi-Fi Direct service discovery with TXT `npub`, `v` and `port` (the engine's UDP port: P2P discovery has no SRV
 * record to carry it; never an IP). On a match the phone with the LARGER npub asks to connect as client and the
 * smaller one becomes group owner, so both agree. The other phone's system asks once to accept ("Invitation to
 * connect"). The client then dials the owner's address (192.168.49.x) through the engine; the owner learns the
 * client's address from its first packet, so it reports the client with no address.
 *
 * One group at a time (Android allows one). Runs on its own thread; [onSightings] gets the whole list each change.
 */
class WifiDirectLane(private val context: Context) : NearbyLane {
    override val kind = NearbyLaneKind.WIFI_DIRECT

    /** The running lane, or null. Only start()/stop() (the service's tick) swap it; everything inside is lane-thread only. */
    @Volatile private var run: Run? = null

    override fun isUsable(): Boolean =
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT) && NearbyLanes.canFindWifiPeers(context)

    @SuppressLint("MissingPermission")
    override fun start(ownNpub: String, enginePort: Int, onSightings: (List<NearbySighting>) -> Unit) {
        if (run != null) stop()
        val m = ContextCompat.getSystemService(context, WifiP2pManager::class.java) ?: return
        val t = HandlerThread("nearby-p2p").also { it.start() }
        val r = Run(m, t, ownNpub, enginePort, onSightings)
        run = r
        // All setup, like every other touch of the lane's state, happens on its own thread.
        r.handler.post { r.begin() }
    }

    /** Tears down on the lane's thread and waits (up to 2 s) so nothing of this run reports after stop() returns. */
    override fun stop() {
        val r = run ?: return
        run = null
        r.stopped = true
        if (Looper.myLooper() == r.thread.looper) {
            r.end()
        } else {
            val done = CountDownLatch(1)
            if (r.handler.postAtFrontOfQueue { try { r.end() } finally { done.countDown() } }) {
                if (!done.await(STOP_WAIT_MS, TimeUnit.MILLISECONDS)) Log.w(TAG, "stop did not finish in time")
            }
        }
        r.thread.quitSafely()
    }

    /** From the engine each tick ([linkedNow]): read on the lane thread. */
    @Volatile private var linked: Set<String> = emptySet()

    override fun linkedNow(npubs: Set<String>) {
        linked = npubs
    }

    private inner class Run(
        val manager: WifiP2pManager,
        val thread: HandlerThread,
        val ownNpub: String,
        val enginePort: Int,
        onSightings: (List<NearbySighting>) -> Unit,
    ) {
        val handler = Handler(thread.looper)

        /** Set by stop() from any thread; every callback checks it first. */
        @Volatile var stopped = false
        private var report: (List<NearbySighting>) -> Unit = onSightings
        private var channel: WifiP2pManager.Channel? = null
        private var receiver: BroadcastReceiver? = null

        /** By device (MAC) address, from TXT records. Unauthenticated: entries expire and the map is capped. */
        private val found = HashMap<String, WifiDirectRules.Found>()
        /** Devices whose ask went unanswered, until when they are skipped. */
        private val rested = HashMap<String, Long>()
        private var group: WifiP2pGroup? = null
        private var info: WifiP2pInfo? = null
        private var asking: String? = null
        private var askingNpub: String? = null
        private var askedAt = 0L
        /** networkName of the group our own connect() formed; the only group stop() removes. */
        private var ourGroup: String? = null

        @SuppressLint("MissingPermission")
        fun begin() {
            if (stopped) return
            val ch = manager.initialize(context, thread.looper) { Log.w(TAG, "channel lost") } ?: return
            channel = ch
            receiver = object : BroadcastReceiver() {
                override fun onReceive(c: Context, i: Intent) {
                    if (!stopped && i.action == WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION) refreshGroup()
                }
            }.also {
                ContextCompat.registerReceiver(
                    context, it, IntentFilter(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION), null, handler,
                    ContextCompat.RECEIVER_NOT_EXPORTED,
                )
            }
            manager.setDnsSdResponseListeners(ch, { _, _, _ -> }) { fullDomain, txt, device ->
                if (stopped || !fullDomain.contains(NearbyAdvert.SERVICE_TYPE)) return@setDnsSdResponseListeners
                val npub = NearbyAdvert.peerNpub(txt, ownNpub) ?: return@setDnsSdResponseListeners
                val port = WifiDirectRules.port(txt) ?: return@setDnsSdResponseListeners
                WifiDirectRules.remember(found, WifiDirectRules.Found(npub, port, device.deviceAddress, System.currentTimeMillis()))
                maybeConnect()
                publish()
            }
            val txt = NearbyAdvert.txt(ownNpub) + ("port" to enginePort.toString())
            manager.addLocalService(ch, WifiP2pDnsSdServiceInfo.newInstance(NearbyAdvert.randomServiceName(), NearbyAdvert.SERVICE_TYPE, txt), logged("advert"))
            manager.addServiceRequest(ch, WifiP2pDnsSdServiceRequest.newInstance(NearbyAdvert.SERVICE_TYPE), logged("request"))
            discover()
            refreshGroup()
        }

        /** Service discovery stops by itself after about two minutes: ask again every 30 s, and drop stale peers. */
        @SuppressLint("MissingPermission")
        private fun discover() {
            if (stopped) return
            val ch = channel ?: return
            manager.discoverServices(ch, logged("discover"))
            if (WifiDirectRules.prune(found, System.currentTimeMillis())) publish()
            maybeConnect()
            handler.postDelayed({ discover() }, REDISCOVER_MS)
        }

        @SuppressLint("MissingPermission")
        private fun refreshGroup() {
            val ch = channel ?: return
            manager.requestConnectionInfo(ch) { i ->
                if (stopped) return@requestConnectionInfo
                info = i
                manager.requestGroupInfo(ch) { g ->
                    if (stopped) return@requestGroupInfo
                    group = g
                    val asked = asking
                    when {
                        g == null -> ourGroup = null
                        // Formed with the device we asked: that one is ours to remove later.
                        asked != null && asked in WifiDirectRules.groupMembers(g.owner?.deviceAddress, g.clientList.map { it.deviceAddress }) -> {
                            ourGroup = g.networkName
                            asking = null
                        }
                    }
                    publish()
                }
            }
        }

        /** Larger npub asks; one group at a time; one ask per 60 s, then that device rests and the next one is asked. */
        @SuppressLint("MissingPermission")
        private fun maybeConnect() {
            if (stopped || group != null || info?.groupFormed == true) return
            val now = System.currentTimeMillis()
            val asked = asking
            if (asked != null) {
                if (now - askedAt < ASK_EVERY_MS) return
                rested[asked] = now + REST_MS
                // Rest the npub too: a fake advert that rotates its device address must not win every ask (Tron low a).
                askingNpub?.let { rested[WifiDirectRules.npubKey(it)] = now + REST_MS }
                asking = null
                askingNpub = null
                channel?.let { manager.cancelConnect(it, logged("cancel")) }
            }
            val target = WifiDirectRules.target(found.values, ownNpub, rested, now, linked) ?: return
            val config = WifiP2pConfig().apply {
                deviceAddress = target.device
                groupOwnerIntent = 0 // we want to be the client: the smaller npub owns the group
            }
            asking = target.device
            askingNpub = target.npub
            askedAt = now
            manager.connect(channel, config, logged("connect"))
        }

        private fun publish() {
            if (stopped) return
            val g = group
            val i = info
            val ownerHost = i?.groupOwnerAddress?.hostAddress
            val out = found.values.map { f ->
                if (i?.groupFormed == true && !i.isGroupOwner && f.device == g?.owner?.deviceAddress && ownerHost != null) {
                    NearbySighting(kind, f.npub, "$ownerHost:${f.port}", mustDial = true)
                } else {
                    NearbySighting(kind, f.npub, null)
                }
            }
            report(WifiDirectRules.onePerNpub(out))
        }

        /** Lane thread only. After this, nothing of this run touches the radio or reports again. */
        @SuppressLint("MissingPermission")
        fun end() {
            stopped = true
            report = {}
            handler.removeCallbacksAndMessages(null)
            receiver?.let { runCatching { context.unregisterReceiver(it) } }
            receiver = null
            val ch = channel ?: return
            channel = null
            runCatching {
                manager.clearLocalServices(ch, null)
                manager.clearServiceRequests(ch, null)
                manager.stopPeerDiscovery(ch, null)
                if (asking != null) manager.cancelConnect(ch, null)
                val g = group
                if (g != null && ourGroup != null && g.networkName == ourGroup) manager.removeGroup(ch, null)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) ch.close()
            }.onFailure { Log.w(TAG, "stop: ${it.message}") }
            found.clear()
            rested.clear()
            group = null
            info = null
            asking = null
            ourGroup = null
        }
    }

    private fun logged(what: String) = object : WifiP2pManager.ActionListener {
        override fun onSuccess() {}
        override fun onFailure(reason: Int) { Log.w(TAG, "$what failed: $reason") }
    }

    private companion object {
        const val TAG = "NearbyWifiDirect"
        const val REDISCOVER_MS = 30_000L
        const val ASK_EVERY_MS = 60_000L
        const val REST_MS = 5 * 60_000L
        const val STOP_WAIT_MS = 2_000L
    }
}

/** Wi-Fi Direct's pure rules, tested without radios. */
object WifiDirectRules {
    /** The TXT `port`, 1-65535, or null. */
    fun port(txt: Map<String, String>): Int? = txt["port"]?.trim()?.toIntOrNull()?.takeIf { it in 1..65535 }

    /** The larger npub asks to join as client; the smaller one becomes group owner. */
    fun weAsk(own: String, peer: String): Boolean = own > peer

    fun groupMembers(owner: String?, clients: List<String>): Set<String> = (clients + listOfNotNull(owner)).toSet()

    /** A phone seen in a TXT record, by its Wi-Fi Direct device address. */
    data class Found(val npub: String, val port: Int, val device: String, val lastSeen: Long)

    /** A TXT record not heard again for this long is dropped (discovery repeats every 30 s). */
    const val FOUND_TTL_MS = 90_000L
    /** TXT records are not authenticated: never keep more than this many. */
    const val MAX_FOUND = 16

    /** Adds or refreshes [f]; when full, the entry heard longest ago goes. */
    fun remember(found: MutableMap<String, Found>, f: Found) {
        found[f.device] = f
        while (found.size > MAX_FOUND) {
            val oldest = found.values.minByOrNull { it.lastSeen } ?: break
            found.remove(oldest.device)
        }
    }

    /** Drops entries older than [FOUND_TTL_MS]. True when something went. */
    fun prune(found: MutableMap<String, Found>, now: Long): Boolean =
        found.values.removeAll { now - it.lastSeen > FOUND_TTL_MS }

    /**
     * Who we ask next: a peer we should ask (larger npub asks), not already linked by the engine, whose device and
     * npub are not resting, smallest npub first.
     */
    fun target(found: Collection<Found>, own: String, restedUntil: Map<String, Long>, now: Long, linked: Set<String> = emptySet()): Found? =
        found.filter {
            weAsk(own, it.npub) && it.npub !in linked &&
                (restedUntil[it.device] ?: 0L) <= now && (restedUntil[npubKey(it.npub)] ?: 0L) <= now
        }.minByOrNull { it.npub }

    /** The rest-map key for an npub (device keys are MAC addresses, so they never clash). */
    fun npubKey(npub: String): String = "npub:$npub"

    /** One sighting per npub, preferring one that carries an address (a second device with the same npub can't hide it). */
    fun onePerNpub(list: List<NearbySighting>): List<NearbySighting> =
        list.sortedByDescending { it.address != null }.distinctBy { it.npub }
}
