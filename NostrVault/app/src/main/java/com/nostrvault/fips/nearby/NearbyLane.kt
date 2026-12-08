package com.nostrvault.fips.nearby

/** How a nearby phone was found. The label is what Settings → Mesh shows. */
enum class NearbyLaneKind(val label: String) {
    WIFI_DIRECT("Wi-Fi Direct"),
    LOCAL_WIFI("Same Wi-Fi or hotspot"),
    BLUETOOTH("Bluetooth"),
}

/**
 * A phone a lane can see now. [address] is `ip:port` the engine can dial ([com.nostrvault.fips.FipsBridge.connectLocal]),
 * or null while the lane cannot give one yet (a Wi-Fi Direct group owner learns its client's address only from the
 * client's first packet). [mustDial]: this side has to dial whatever the npub order (a Wi-Fi Direct client).
 */
data class NearbySighting(
    val lane: NearbyLaneKind,
    val npub: String,
    val address: String?,
    val mustDial: Boolean = false,
)

/**
 * One radio behind the nearby service. Started with this phone's mesh npub and the engine's UDP port, it reports
 * everything it sees through [onSightings] (the whole list each time). Stopped when the switch goes off or the mesh
 * stops. Callbacks may come on any thread.
 */
interface NearbyLane {
    val kind: NearbyLaneKind

    /** False when this phone has no such radio, or the permission is missing: the lane is skipped. */
    fun isUsable(): Boolean

    fun start(ownNpub: String, enginePort: Int, onSightings: (List<NearbySighting>) -> Unit)

    fun stop()

    /** The npubs the engine has a direct link to now, each tick: a lane need not ask for those again. */
    fun linkedNow(npubs: Set<String>) {}
}
