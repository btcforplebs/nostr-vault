package com.nostrvault.fips

import android.util.Log
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/**
 * JNI bridge to the FIPS mesh (libnvfips.so, Rust; see fips-v2-android/).
 *
 * Upstream FIPS runs inside the app with an app-owned TUN, so no VpnService is
 * needed and the phone's one VPN slot stays free. Peers are introduced over
 * ordinary Nostr relays, with no transit server. Control plane only: packets
 * never cross JNI.
 *
 * The library is optional. It is built for arm64-v8a only, and a checkout
 * without it still builds. [isAvailable] is false in that case and every call
 * is a no-op, so the UI can say so plainly rather than crash.
 */
object FipsBridge {
    private const val TAG = "FipsBridge"

    /** False when this build has no libnvfips.so for the device's ABI. */
    @Volatile
    var isAvailable: Boolean = false
        private set

    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    /**
     * Counts engine stops. The next start binds a new UDP port, so anything that advertised the old
     * one (the nearby lanes) compares this to know it must advertise again: a restart (stop, then
     * start) can finish between two of its ticks and never show as stopped.
     */
    @Volatile
    var generation: Long = 0L
        private set

    init {
        try {
            System.loadLibrary("nvfips")
            isAvailable = true
            Log.i(TAG, "libnvfips.so loaded")
        } catch (e: UnsatisfiedLinkError) {
            isAvailable = false
            Log.w(TAG, "FIPS mesh unavailable in this build: ${e.message}")
        }
    }

    /**
     * Start the node under [nsec], reachable only by [options].peers.
     *
     * Pass the *same* nsec every launch: the npub derived from it is the
     * address peers use. Returns 0 on success, negative on failure, and is
     * idempotent — starting a running node returns 0 without changing it.
     */
    fun start(nsec: String, options: FipsStartOptions = FipsStartOptions()): Int =
        if (!isAvailable) ERR_UNAVAILABLE else {
            com.nostrvault.fips.nearby.BleBridge.setWanted(options.ble)
            nativeStart(nsec, json.encodeToString(options))
        }

    /** A fresh network identity to persist. Null if the library is absent. */
    fun generateNsec(): String? =
        if (!isAvailable) null else nativeGenerateNsec()

    /** Current state. Never null; reports [FipsStatus.stopped] when unavailable. */
    fun status(): FipsStatus {
        if (!isAvailable) return FipsStatus.stopped
        val raw = nativeStatusJSON() ?: return FipsStatus.stopped
        return parseStatus(raw)
    }

    internal fun parseStatus(raw: String): FipsStatus = try {
        json.decodeFromString<FipsStatus>(raw)
    } catch (e: Exception) {
        Log.w(TAG, "unparseable status: $raw")
        FipsStatus.stopped
    }

    internal fun encodeOptions(options: FipsStartOptions): String = json.encodeToString(options)

    /**
     * Share a local TCP port on the mesh (sharing on). Returns once a friend
     * can connect. One port at a time: a different one gives
     * [ERR_ALREADY_EXPORTED] until [unexport]. 0 on success, negative on failure.
     */
    fun export(localPort: Int): Int =
        if (!isAvailable) ERR_UNAVAILABLE else nativeExport(localPort)

    /**
     * Stop sharing, without stopping the node. Friends' connections in
     * progress are cut; reading friends' vaults carries on.
     */
    fun unexport(): Int =
        if (!isAvailable) ERR_UNAVAILABLE else nativeUnexport()

    /**
     * A URL base, `http://127.0.0.1:<port>/<token>`, whose requests reach
     * [npub]'s shared relay over the mesh: append `/<sha256>` for a blob. The
     * same npub gets the same URL, and it works while this phone is sharing
     * too. Any npub works; one the node did not start with is added as a peer.
     * The token keeps other apps on the phone out: never log the URL.
     * Blocks up to 10 s: call it off the main thread.
     */
    fun ingress(npub: String): FipsIngress {
        if (!isAvailable) return FipsIngress(error = ERR_UNAVAILABLE)
        val result = nativeIngress(npub) ?: return FipsIngress(error = ERR_START)
        return result.toIntOrNull()?.let { FipsIngress(error = it) } ?: FipsIngress(url = result)
    }

    /**
     * Reach a FIPS-only NIP-46 signer (Clave FIPS) on mesh TCP [port] of its
     * node, with no Nostr: dialed at [addrs] (`host:port`, UDP), or with no
     * addresses found by npub through the tree ([ERR_NO_TREE] until this node
     * has a place in it). Like [ingress], a loopback URL base
     * on success; open a WebSocket on it. Never log the URL. Blocks up to
     * ~10 s per address: call it off the main thread.
     */
    fun signerIngress(npub: String, addrs: List<String>, port: Int = 80): FipsIngress {
        if (!isAvailable) return FipsIngress(error = ERR_UNAVAILABLE)
        if (port !in 1..65535) return FipsIngress(error = ERR_CONFIG)
        val result = nativeSignerIngress(npub, json.encodeToString(addrs), port) ?: return FipsIngress(error = ERR_START)
        return result.toIntOrNull()?.let { FipsIngress(error = it) } ?: FipsIngress(url = result)
    }

    /**
     * Hand signed events (one JSON object or a list) to the browser relay page
     * [relayNpub] over the mesh. Blocks up to [timeoutMs]: call it off the main
     * thread. The library's result JSON, or a negative code. Needs a node
     * started with [FipsStartOptions.relaySocket].
     */
    fun relayPush(relayNpub: String, eventsJson: String, timeoutMs: Int = 90_000): FipsRelayPush {
        if (!isAvailable) return FipsRelayPush(error = ERR_UNAVAILABLE)
        val result = nativeRelayPush(relayNpub, eventsJson, timeoutMs) ?: return FipsRelayPush(error = ERR_START)
        return result.toIntOrNull()?.let { FipsRelayPush(error = it) } ?: FipsRelayPush(json = result)
    }

    /**
     * Dial [npub] at [addr], a nearby phone's `ip:port` on a link the OS joined
     * with no internet: Wi-Fi Direct (192.168.49.x), a hotspot or one shared
     * Wi-Fi. Private or link-local IPv4 only; anything else is [ERR_CONFIG].
     * The engine does not redial: call again when the link drops, or every
     * minute while the peer is still found. Blocks up to 10 s: off the main thread.
     */
    fun connectLocal(npub: String, addr: String): Int =
        if (!isAvailable) ERR_UNAVAILABLE else nativeConnectLocal(npub, addr)

    /** The port the engine's UDP socket is bound to (for a nearby advert), or a negative code. Blocks up to 2 s. */
    fun udpPort(): Int =
        if (!isAvailable) ERR_UNAVAILABLE else nativeUdpPort()

    fun stop() {
        if (isAvailable) {
            nativeStop()
            generation++
        }
    }

    // Mirrors the ERR_* constants in fips-v2-android/src/lib.rs.
    const val ERR_CONFIG = -1
    const val ERR_UNSUPPORTED = -2
    const val ERR_NOT_RUNNING = -3
    const val ERR_ALREADY_EXPORTED = -4
    const val ERR_START = -5
    const val ERR_BAD_NPUB = -6
    const val ERR_RELAY_OFF = -7
    const val ERR_BAD_EVENTS = -8
    /** `ingress` to an npub outside [FipsStartOptions.ownDevices]: the dial would send it this device's address. */
    const val ERR_NOT_OWN = -9
    /** `ingress` over the mesh before the node has a tree parent: no route yet, ask again. */
    const val ERR_NO_TREE = -10
    const val ERR_UNAVAILABLE = -100

    private external fun nativeStart(nsec: String, optionsJson: String): Int
    private external fun nativeGenerateNsec(): String?
    private external fun nativeStatusJSON(): String?
    private external fun nativeExport(localPort: Int): Int
    private external fun nativeUnexport(): Int
    // The URL, or the negative code as text.
    private external fun nativeIngress(npub: String): String?
    // The result JSON, or the negative code as text.
    private external fun nativeRelayPush(relayNpub: String, eventsJson: String, timeoutMs: Int): String?
    private external fun nativeStop()
    // The URL, or the negative code as text.
    private external fun nativeSignerIngress(npub: String, addrsJson: String, port: Int): String?
    private external fun nativeConnectLocal(npub: String, addr: String): Int
    private external fun nativeUdpPort(): Int
}

/** [FipsBridge.relayPush]: the library's result [json] on success, else a negative [error]. */
data class FipsRelayPush(val json: String? = null, val error: Int = 0)

/** [FipsBridge.ingress]: a [url] base on success, else a negative [error]. */
data class FipsIngress(val url: String? = null, val error: Int = 0)

/** What [FipsBridge.start] passes to the library, as JSON. */
@Serializable
data class FipsStartOptions(
    /**
     * Npubs dialed at start. Not an allowlist: without [ownDevices] anyone can
     * reach this device, and `ingress` dials any npub on demand.
     */
    val peers: List<String> = emptyList(),
    /** Advert and signaling relays. Empty keeps the library's defaults. */
    val relays: List<String> = emptyList(),
    @SerialName("udp_port") val udpPort: Int = 0,
    /** Offer private LAN addresses to peers. Needed when both are on one network. */
    val lan: Boolean = false,
    /** Sharing stops once the mesh has been sent this much. 0 keeps the library default. */
    @SerialName("max_serve_bytes") val maxServeBytes: Long = 0,
    /** Also peer with the public seeds the browser relay page is on. */
    @SerialName("public_seeds") val publicSeeds: Boolean = false,
    /** Datagram API socket inside the app's files dir; empty leaves [FipsBridge.relayPush] off. */
    @SerialName("relay_socket") val relaySocket: String = "",
    /**
     * The owner's devices (My Devices). Set, only they get this device's
     * address (offers from anyone else go unanswered) and only they reach the
     * exported port; `ingress` to anyone else returns [FipsBridge.ERR_NOT_OWN]
     * unless [readAnyone]. Empty leaves the device open to anyone, as before.
     */
    @SerialName("own_devices") val ownDevices: List<String> = emptyList(),
    /**
     * With [ownDevices]: the loopback port everyone else reaches while sharing,
     * capped. Haven's mesh door, never the relay port. 0: they get silence.
     */
    @SerialName("strangers_port") val strangersPort: Int = 0,
    /**
     * With [ownDevices]: `ingress` also opens anyone else's vault, through the
     * public seeds with no dial, so it never gets this device's address.
     */
    @SerialName("read_anyone") val readAnyone: Boolean = false,
    /** No Nostr advert, rendezvous or signal: peers only at fixed addresses (the FIPS signer path). */
    @SerialName("nostr_off") val nostrOff: Boolean = false,
    /**
     * Carry a Bluetooth LE transport (Find phones nearby, with Bluetooth allowed). Not sent to the library as JSON:
     * [FipsBridge.start] hands it over separately (BleBridge.setWanted).
     */
    @kotlinx.serialization.Transient val ble: Boolean = false,
)

/**
 * Snapshot of the node, as the library serialises it.
 *
 * `npub` and `address` are absent while stopped, so they are nullable rather
 * than defaulted to a blank string that would render as an empty address.
 */
@Serializable
data class FipsStatus(
    val running: Boolean = false,
    val npub: String? = null,
    val address: String? = null,
    @SerialName("uptime_s") val uptimeSeconds: Long = 0,
    /**
     * Ports actually offered on the mesh, as the library reports them.
     *
     * Read from the library rather than from the setting that asked for it:
     * the setting says what was wanted, and this says what a peer can reach.
     */
    val exported: List<Int> = emptyList(),
    /** Npubs of peers currently connected. */
    val peers: List<String> = emptyList(),
    /** Npubs with an established session, direct or through a public seed ([MeshReach.viaSeed]). */
    val sessions: List<String> = emptyList(),
    /** Friends' vaults opened with [FipsBridge.ingress], and their loopback ports (no tokens). */
    val reading: List<FipsReading> = emptyList(),
    val counters: FipsCounters = FipsCounters(),
    /** The mesh pulled [maxServeBytes] and the library stopped sharing. */
    @SerialName("cap_reached") val capReached: Boolean = false,
    @SerialName("max_serve_bytes") val maxServeBytes: Long = 0,
    /** With My Devices set: everyone else's traffic, through the door. Absent on an open node. */
    val strangers: FipsStrangers? = null,
) {
    /**
     * What the share limit counts: visitors' bytes. On an open node that is everyone the stack
     * served; with My Devices set it is strangers only, since own devices are not capped and
     * [counters] then holds theirs alone (Tron, #1025).
     */
    val visitorServedTx: Long get() = strangers?.tx ?: counters.servedTx

    /** Everything served, own devices and strangers, for the Sharing line. */
    val servedRequests: Long get() = counters.servedTotal + (strangers?.total ?: 0)
    val servedBytes: Long get() = counters.servedTx + (strangers?.tx ?: 0)

    companion object {
        val stopped = FipsStatus()
    }
}

/** Strangers' side of an own-devices node, as `status_json` reports it. */
@Serializable
data class FipsStrangers(
    val open: Long = 0,
    val total: Long = 0,
    val refused: Long = 0,
    val rx: Long = 0,
    val tx: Long = 0,
)

@Serializable
data class FipsReading(val npub: String, val port: Int)

/**
 * Served = friends reading this phone's relay; read = this phone reading
 * theirs. `Rx` is bytes from the mesh, `Tx` bytes sent to it. `Open` counts
 * connections now, `Total` since the node started.
 */
@Serializable
data class FipsCounters(
    @SerialName("served_open") val servedOpen: Long = 0,
    @SerialName("served_total") val servedTotal: Long = 0,
    @SerialName("served_rx") val servedRx: Long = 0,
    @SerialName("served_tx") val servedTx: Long = 0,
    @SerialName("read_open") val readOpen: Long = 0,
    @SerialName("read_total") val readTotal: Long = 0,
    @SerialName("read_rx") val readRx: Long = 0,
    @SerialName("read_tx") val readTx: Long = 0,
    /** Mesh connections turned away or cut by a per-visitor cap. */
    @SerialName("served_refused") val servedRefused: Long = 0,
)
