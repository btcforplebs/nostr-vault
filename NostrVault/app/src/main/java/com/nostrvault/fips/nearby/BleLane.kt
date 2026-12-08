package com.nostrvault.fips.nearby

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log

/**
 * Bluetooth LE lane (plan L6): upstream FIPS's own BLE transport, with this phone's Bluetooth as its radio
 * ([BleRadioJni]). The only lane that can find a phone with no shared Wi-Fi at all; slow (tens of KB/s). The engine
 * finds, dials and checks peers itself, so this lane only installs the radio while it runs: it reports no sightings
 * (a BLE peer shows in Settings once the engine links it). Needs Android 10+ for L2CAP channels.
 *
 * The lane runs whenever the phone has a BLE radio, and puts the radio in or takes it out on every tick as
 * Bluetooth and its permission come and go ([NearbyLanes.canUseBluetooth]): turned on later, or allowed later in
 * system Settings, BLE starts without toggling the switch. The engine's own BLE transport follows through
 * FipsMeshManager.applyNearby.
 */
class BleLane(private val context: Context) : NearbyLane {
    override val kind = NearbyLaneKind.BLUETOOTH
    private var radio: BleRadioJni? = null

    @Volatile private var running = false

    override fun isUsable(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)

    override fun start(ownNpub: String, enginePort: Int, onSightings: (List<NearbySighting>) -> Unit) {
        running = true
        sync()
    }

    /** Each service tick: follow Bluetooth on/off and a permission granted or taken back. */
    override fun linkedNow(npubs: Set<String>) = sync()

    override fun stop() {
        running = false
        sync()
    }

    @Synchronized
    private fun sync() {
        val want = running && NearbyLanes.canUseBluetooth(context)
        if (want && radio == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            radio = BleRadioJni(context).also { BleBridge.install(it) }
            Log.i(TAG, "Bluetooth radio in")
        } else if (!want && radio != null) {
            BleBridge.install(null)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) radio?.shutdown()
            radio = null
            Log.i(TAG, "Bluetooth radio out")
        }
    }

    private companion object {
        const val TAG = "NearbyBle"
    }
}
