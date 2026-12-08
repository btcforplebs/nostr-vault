package com.nostrvault.fips.nearby

import android.content.Context
import android.os.Build

/**
 * Bluetooth LE lane (plan L6): upstream FIPS's own BLE transport, with this phone's Bluetooth as its radio
 * ([BleRadioJni]). The only lane that can find a phone with no shared Wi-Fi at all; slow (tens of KB/s). The engine
 * finds, dials and checks peers itself, so this lane only installs the radio while it runs: it reports no sightings
 * (a BLE peer shows in Settings once the engine links it). Needs Android 10+ for L2CAP channels.
 */
class BleLane(private val context: Context) : NearbyLane {
    override val kind = NearbyLaneKind.BLUETOOTH
    private var radio: BleRadioJni? = null

    override fun isUsable(): Boolean = NearbyLanes.canUseBluetooth(context)

    override fun start(ownNpub: String, enginePort: Int, onSightings: (List<NearbySighting>) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || radio != null) return
        radio = BleRadioJni(context).also { BleBridge.install(it) }
    }

    override fun stop() {
        BleBridge.install(null)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) radio?.shutdown()
        radio = null
    }
}
