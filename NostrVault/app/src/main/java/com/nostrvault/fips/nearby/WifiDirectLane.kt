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
import android.util.Log
import androidx.core.content.ContextCompat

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

    private data class Found(val npub: String, val port: Int, val device: String)

    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var manager: WifiP2pManager? = null
    private var channel: WifiP2pManager.Channel? = null
    private var receiver: BroadcastReceiver? = null
    private var ownNpub = ""
    private var report: (List<NearbySighting>) -> Unit = {}

    /** By device (MAC) address, from TXT records. */
    private val found = HashMap<String, Found>()
    private var group: WifiP2pGroup? = null
    private var info: WifiP2pInfo? = null
    private var asking: String? = null
    private var askedAt = 0L
    private var weFormed = false

    override fun isUsable(): Boolean =
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT) && NearbyLanes.canFindWifiPeers(context)

    @SuppressLint("MissingPermission")
    override fun start(ownNpub: String, enginePort: Int, onSightings: (List<NearbySighting>) -> Unit) {
        val m = ContextCompat.getSystemService(context, WifiP2pManager::class.java) ?: return
        this.ownNpub = ownNpub
        report = onSightings
        val t = HandlerThread("nearby-p2p").also { it.start() }
        val h = Handler(t.looper)
        thread = t
        handler = h
        manager = m
        val ch = m.initialize(context, t.looper) { Log.w(TAG, "channel lost") } ?: return
        channel = ch

        receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                if (i.action == WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION) refreshGroup()
            }
        }.also {
            ContextCompat.registerReceiver(
                context, it, IntentFilter(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION), null, h,
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        }

        m.setDnsSdResponseListeners(ch, { _, _, _ -> }) { fullDomain, txt, device ->
            if (!fullDomain.contains(NearbyAdvert.SERVICE_TYPE)) return@setDnsSdResponseListeners
            val npub = NearbyAdvert.peerNpub(txt, ownNpub) ?: return@setDnsSdResponseListeners
            val port = WifiDirectRules.port(txt) ?: return@setDnsSdResponseListeners
            found[device.deviceAddress] = Found(npub, port, device.deviceAddress)
            maybeConnect()
            publish()
        }
        val txt = NearbyAdvert.txt(ownNpub) + ("port" to enginePort.toString())
        m.addLocalService(ch, WifiP2pDnsSdServiceInfo.newInstance(NearbyAdvert.randomServiceName(), NearbyAdvert.SERVICE_TYPE, txt), logged("advert"))
        m.addServiceRequest(ch, WifiP2pDnsSdServiceRequest.newInstance(NearbyAdvert.SERVICE_TYPE), logged("request"))
        // Everything that reads or writes found/group/info runs on the lane's thread from here on.
        h.post {
            discover()
            refreshGroup()
        }
    }

    /** Service discovery stops by itself after about two minutes: ask again every 30 s. */
    @SuppressLint("MissingPermission")
    private fun discover() {
        val m = manager ?: return
        val ch = channel ?: return
        m.discoverServices(ch, logged("discover"))
        maybeConnect()
        handler?.postDelayed({ discover() }, REDISCOVER_MS)
    }

    @SuppressLint("MissingPermission")
    private fun refreshGroup() {
        val m = manager ?: return
        val ch = channel ?: return
        m.requestConnectionInfo(ch) { i ->
            if (manager == null) return@requestConnectionInfo
            info = i
            m.requestGroupInfo(ch) { g ->
                if (manager == null) return@requestGroupInfo
                group = g
                if (g == null) weFormed = false
                publish()
            }
        }
    }

    /** Larger npub asks; one group at a time; one ask per 60 s while the other phone decides. */
    @SuppressLint("MissingPermission")
    private fun maybeConnect() {
        if (group != null || info?.groupFormed == true) return
        val now = System.currentTimeMillis()
        if (asking != null && now - askedAt < ASK_EVERY_MS) return
        val target = found.values.filter { WifiDirectRules.weAsk(ownNpub, it.npub) }.minByOrNull { it.npub } ?: return
        val config = WifiP2pConfig().apply {
            deviceAddress = target.device
            groupOwnerIntent = 0 // we want to be the client: the smaller npub owns the group
        }
        asking = target.npub
        askedAt = now
        weFormed = true
        manager?.connect(channel, config, logged("connect"))
    }

    private fun publish() {
        val g = group
        val i = info
        val inGroup = WifiDirectRules.groupMembers(g?.owner?.deviceAddress, g?.clientList?.map { it.deviceAddress }.orEmpty())
        val ownerHost = i?.groupOwnerAddress?.hostAddress
        val out = found.values.map { f ->
            val member = f.device in inGroup
            when {
                member && i?.groupFormed == true && !i.isGroupOwner && f.device == g?.owner?.deviceAddress && ownerHost != null ->
                    NearbySighting(kind, f.npub, "$ownerHost:${f.port}", mustDial = true)
                else -> NearbySighting(kind, f.npub, null)
            }
        }
        report(out.distinctBy { it.npub })
    }

    @SuppressLint("MissingPermission")
    override fun stop() {
        val h = handler ?: return
        val t = thread
        receiver?.let { runCatching { context.unregisterReceiver(it) } }
        receiver = null
        h.removeCallbacksAndMessages(null)
        // On the lane's thread, like every other touch of its state; quitSafely runs it before the thread ends.
        h.post {
            val m = manager
            val ch = channel
            if (m != null && ch != null) {
                m.clearLocalServices(ch, null)
                m.clearServiceRequests(ch, null)
                m.stopPeerDiscovery(ch, null)
                if (weFormed || group?.isGroupOwner == true) m.removeGroup(ch, null)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) ch.close()
            }
            manager = null
            channel = null
            found.clear()
            group = null
            info = null
            asking = null
            weFormed = false
            report(emptyList())
        }
        t?.quitSafely()
        thread = null
        handler = null
    }

    private fun logged(what: String) = object : WifiP2pManager.ActionListener {
        override fun onSuccess() {}
        override fun onFailure(reason: Int) { Log.w(TAG, "$what failed: $reason") }
    }

    private companion object {
        const val TAG = "NearbyWifiDirect"
        const val REDISCOVER_MS = 30_000L
        const val ASK_EVERY_MS = 60_000L
    }
}

/** Wi-Fi Direct's pure rules, tested without radios. */
object WifiDirectRules {
    /** The TXT `port`, 1-65535, or null. */
    fun port(txt: Map<String, String>): Int? = txt["port"]?.trim()?.toIntOrNull()?.takeIf { it in 1..65535 }

    /** The larger npub asks to join as client; the smaller one becomes group owner. */
    fun weAsk(own: String, peer: String): Boolean = own > peer

    fun groupMembers(owner: String?, clients: List<String>): Set<String> = (clients + listOfNotNull(owner)).toSet()
}
