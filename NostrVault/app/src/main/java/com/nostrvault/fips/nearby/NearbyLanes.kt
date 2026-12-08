package com.nostrvault.fips.nearby

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat

/** Every nearby radio this build has, and the permissions they need. Each lane PR adds itself to [all]. */
object NearbyLanes {
    fun all(context: Context): List<NearbyLane> =
        listOf(WifiDirectLane(context.applicationContext), NsdLane(context.applicationContext), BleLane(context.applicationContext))

    /**
     * Runtime permissions the switch asks for: finding Wi-Fi peers without location on Android 13+, and location
     * (the only way to see Wi-Fi peers) on older phones. Notifications so the "Looking" notice shows.
     */
    fun permissions(): Array<String> = buildList {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            add(Manifest.permission.NEARBY_WIFI_DEVICES)
            add(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            add(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) addAll(BLUETOOTH)
    }.toTypedArray()

    /** Bluetooth's own ask (Android 12+). Optional: refused, the Wi-Fi lanes still run and BLE is skipped. */
    private val BLUETOOTH = listOf(
        Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT,
    )

    fun missing(context: Context): List<String> =
        permissions().filter { ContextCompat.checkSelfPermission(context, it) != PackageManager.PERMISSION_GRANTED }

    /** Wi-Fi peers can be found (POST_NOTIFICATIONS and the optional Bluetooth ask are not needed for that). */
    fun canFindWifiPeers(context: Context): Boolean =
        missing(context).none { it != Manifest.permission.POST_NOTIFICATIONS && it !in BLUETOOTH }

    /**
     * The BLE lane can run: Android 10+ (L2CAP channels), a BLE radio that can advertise, Bluetooth on, and the
     * Bluetooth permissions (12+) or location (10-11, which the Wi-Fi ask already covers).
     */
    fun canUseBluetooth(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        if (!context.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)) return false
        val adapter = ContextCompat.getSystemService(context, android.bluetooth.BluetoothManager::class.java)?.adapter ?: return false
        val perms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) BLUETOOTH else listOf(Manifest.permission.ACCESS_FINE_LOCATION)
        if (perms.any { ContextCompat.checkSelfPermission(context, it) != PackageManager.PERMISSION_GRANTED }) return false
        return runCatching { adapter.isEnabled && adapter.isMultipleAdvertisementSupported }.getOrDefault(false)
    }
}
