package com.nostrvault.fips.nearby

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * Hotspot / same Wi-Fi lane (plan L4): DNS-SD `_fips._udp` over mDNS with NsdManager, the same advert as Apple's
 * NearbyLink (Bonjour), so an iPhone or a Mac on this phone's hotspot (or on one Wi-Fi with it) finds it, and the
 * other way round. TXT `npub` (mesh key) and `v`; the SRV port is the engine's UDP port; the name is random. No IP in
 * the advert: the address comes from mDNS on the local link only.
 *
 * A multicast lock is held while it runs (Wi-Fi drops multicast in power save otherwise). Android 14+ follows each
 * service's address with a service-info callback; older phones resolve one service at a time.
 */
class NsdLane(private val context: Context) : NearbyLane {
    override val kind = NearbyLaneKind.LOCAL_WIFI

    private var nsd: NsdManager? = null
    private var registration: NsdManager.RegistrationListener? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private var lock: WifiManager.MulticastLock? = null
    private var ownNpub = ""
    private var report: (List<NearbySighting>) -> Unit = {}

    /** By service name: what each resolved service says. */
    private val seen = ConcurrentHashMap<String, NearbySighting>()
    private val callbacks = ConcurrentHashMap<String, Any>()
    private val resolveQueue = ArrayDeque<NsdServiceInfo>()
    @Volatile private var resolving = false
    @Volatile private var running = false

    override fun isUsable(): Boolean = ContextCompat.getSystemService(context, NsdManager::class.java) != null

    override fun start(ownNpub: String, enginePort: Int, onSightings: (List<NearbySighting>) -> Unit) {
        val m = ContextCompat.getSystemService(context, NsdManager::class.java) ?: return
        nsd = m
        this.ownNpub = ownNpub
        report = onSightings
        running = true
        lock = ContextCompat.getSystemService(context, WifiManager::class.java)
            ?.createMulticastLock("nostrvault-nearby")?.apply { setReferenceCounted(false); acquire() }

        val info = NsdServiceInfo().apply {
            serviceName = NearbyAdvert.randomServiceName()
            serviceType = NearbyAdvert.SERVICE_TYPE
            port = enginePort
            NearbyAdvert.txt(ownNpub).forEach { (k, v) -> setAttribute(k, v) }
        }
        registration = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(s: NsdServiceInfo) { Log.i(TAG, "advertising") }
            override fun onRegistrationFailed(s: NsdServiceInfo, code: Int) { Log.w(TAG, "advert failed: $code") }
            override fun onServiceUnregistered(s: NsdServiceInfo) {}
            override fun onUnregistrationFailed(s: NsdServiceInfo, code: Int) {}
        }.also { m.registerService(info, NsdManager.PROTOCOL_DNS_SD, it) }

        discovery = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, code: Int) { Log.w(TAG, "browse failed: $code") }
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
            override fun onServiceFound(s: NsdServiceInfo) { if (running) follow(s) }
            override fun onServiceLost(s: NsdServiceInfo) { forget(s.serviceName) }
        }.also { m.discoverServices(NearbyAdvert.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, it) }
    }

    private fun follow(s: NsdServiceInfo) {
        if (callbacks.containsKey(s.serviceName)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) followLive(s) else enqueueResolve(s)
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun followLive(s: NsdServiceInfo) {
        val name = s.serviceName
        val cb = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(code: Int) { callbacks.remove(name) }
            override fun onServiceUpdated(info: NsdServiceInfo) { take(name, info, info.hostAddresses) }
            // Unregistered too: forgetting it alone left it registered, and the phone coming back registered another, so
            // every drop leaked one (NsdManager caps them per app) and stop() could not reach the old ones.
            override fun onServiceLost() { forget(name) }
            override fun onServiceInfoCallbackUnregistered() {}
        }
        callbacks[name] = cb
        runCatching { nsd?.registerServiceInfoCallback(s, executor, cb) }.onFailure { callbacks.remove(name) }
    }

    @Suppress("DEPRECATION")
    private fun enqueueResolve(s: NsdServiceInfo) {
        synchronized(resolveQueue) {
            callbacks[s.serviceName] = Unit
            resolveQueue.addLast(s)
        }
        resolveNext()
    }

    /** Before Android 14 a second resolve while one runs fails, so they go one at a time. */
    @Suppress("DEPRECATION")
    private fun resolveNext() {
        val next = synchronized(resolveQueue) {
            if (resolving || !running) return
            resolveQueue.removeFirstOrNull()?.also { resolving = true }
        } ?: return
        nsd?.resolveService(next, object : NsdManager.ResolveListener {
            override fun onResolveFailed(s: NsdServiceInfo, code: Int) {
                callbacks.remove(s.serviceName)
                resolving = false
                resolveNext()
            }
            override fun onServiceResolved(s: NsdServiceInfo) {
                // Lost while it was resolving: don't bring back a phone that is gone (it would be redialled forever).
                if (callbacks.containsKey(next.serviceName)) take(next.serviceName, s, listOfNotNull(s.host))
                resolving = false
                resolveNext()
            }
        })
    }

    private fun take(name: String, info: NsdServiceInfo, hosts: List<InetAddress>) {
        if (!running) return
        val txt = info.attributes.mapValues { (_, v) -> v?.toString(Charsets.UTF_8).orEmpty() }
        if (!NsdRules.isNostrVaultAdvert(txt)) return
        val npub = NearbyAdvert.peerNpub(txt, ownNpub) ?: return
        val addr = NsdRules.pickAddress(hosts.filterIsInstance<Inet4Address>().mapNotNull { it.hostAddress }, info.port)
        seen[name] = NearbySighting(kind, npub, addr)
        publish()
    }

    private fun forget(name: String, unregister: Boolean = true) {
        val cb = callbacks.remove(name)
        if (unregister && cb is NsdManager.ServiceInfoCallback && Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            runCatching { nsd?.unregisterServiceInfoCallback(cb) }
        }
        if (seen.remove(name) != null) publish()
    }

    private fun publish() {
        // One per npub: a phone can show up on two interfaces (hotspot and Wi-Fi Direct) under two names.
        report(seen.values.groupBy { it.npub }.map { (_, l) -> l.firstOrNull { it.address != null } ?: l.first() })
    }

    override fun stop() {
        running = false
        val m = nsd
        if (m != null) {
            registration?.let { runCatching { m.unregisterService(it) } }
            discovery?.let { runCatching { m.stopServiceDiscovery(it) } }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                callbacks.values.filterIsInstance<NsdManager.ServiceInfoCallback>().forEach { runCatching { m.unregisterServiceInfoCallback(it) } }
            }
        }
        registration = null
        discovery = null
        nsd = null
        callbacks.clear()
        synchronized(resolveQueue) { resolveQueue.clear() }
        seen.clear()
        lock?.takeIf { it.isHeld }?.release()
        lock = null
        report(emptyList())
    }

    private companion object {
        const val TAG = "NearbyNsd"

        /**
         * One callback thread for every run, never shut down: NsdManager still delivers to it after stop()
         * (onServiceInfoCallbackUnregistered), and a shut-down executor rejects that on NsdManager's thread, which
         * crashed the app when the switch went off (Moto, 2026-12-08).
         */
        val executor: java.util.concurrent.ExecutorService = Executors.newSingleThreadExecutor { Thread(it, "nearby-nsd").apply { isDaemon = true } }
    }
}

/** The NSD lane's pure rules, tested without radios. */
object NsdRules {
    /**
     * Ours or Apple's NearbyLink advert, not upstream FIPS LAN discovery (Myco and other FIPS apps also use
     * `_fips._udp`, with a `scope` key such as `fips-overlay-v1`). Joining their overlay is not what this switch
     * promises, so a record with a scope is skipped.
     */
    fun isNostrVaultAdvert(txt: Map<String, String>): Boolean = "scope" !in txt && txt["v"] == NearbyAdvert.VERSION

    /**
     * The address to dial: a private or link-local IPv4 (the only kind connect_local takes), preferring link-local,
     * then the hotspot/Wi-Fi Direct ranges, then any other private one. Null when there is none or no port.
     */
    fun pickAddress(ipv4: List<String>, port: Int): String? {
        if (port !in 1..65535) return null
        val usable = ipv4.filter { isNearbyV4(it) }
        val best = usable.minByOrNull { rank(it) } ?: return null
        return "$best:$port"
    }

    fun isNearbyV4(ip: String): Boolean {
        val p = ip.split('.').mapNotNull { it.toIntOrNull() }
        if (p.size != 4 || p.any { it !in 0..255 }) return false
        return p[0] == 10 || (p[0] == 172 && p[1] in 16..31) || (p[0] == 192 && p[1] == 168) || (p[0] == 169 && p[1] == 254)
    }

    private fun rank(ip: String): Int = when {
        ip.startsWith("169.254.") -> 0
        ip.startsWith("192.168.") -> 1
        ip.startsWith("172.") -> 2
        else -> 3
    }
}
