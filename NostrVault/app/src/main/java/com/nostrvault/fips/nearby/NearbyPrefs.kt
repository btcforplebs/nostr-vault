package com.nostrvault.fips.nearby

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The "Find phones nearby" switch. Off by default; kept on this phone only (Apple: UserDefaults `nearby.enabled`). */
object NearbyPrefs {
    private const val FILE = "nearby"
    private const val KEY_ENABLED = "enabled"

    private val _enabled = MutableStateFlow<Boolean?>(null)

    fun enabled(context: Context): StateFlow<Boolean?> {
        if (_enabled.value == null) _enabled.value = prefs(context).getBoolean(KEY_ENABLED, false)
        return _enabled.asStateFlow()
    }

    fun isEnabled(context: Context): Boolean = enabled(context).value == true

    fun setEnabled(context: Context, on: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, on).apply()
        _enabled.value = on
    }

    /** The engine should carry its BLE transport: the switch is on and Bluetooth can be used ([NearbyLanes.canUseBluetooth]). */
    fun wantsBluetooth(context: Context): Boolean = isEnabled(context) && NearbyLanes.canUseBluetooth(context)

    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)
}
