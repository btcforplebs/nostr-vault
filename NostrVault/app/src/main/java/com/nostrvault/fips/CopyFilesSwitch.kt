package com.nostrvault.fips

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.ui.screens.devices.YourDevicesRules
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/**
 * Tells the engine which files a catch-up may move besides the ones this phone fetches itself (SetCopyFilesC,
 * haven-go copyv2_files.go): whether the owner's other devices may put theirs here, and whether this phone hands its
 * own over. The engine does neither until it is told. Kept current with the switches on Your devices and the network.
 */
object CopyFilesSwitch {
    data class Allowed(val take: Boolean, val give: Boolean)

    /** Taking follows "Keep everything on this phone"; both wait for Wi-Fi while "Only on Wi-Fi" is on. */
    fun allowed(config: HavenConfig, onWiFi: Boolean): Allowed {
        val full = YourDevicesRules.keepsFullCopy(mobileVault = config.fipsShareRelay, stored = config.keepFullCopy)
        return Allowed(
            take = YourDevicesRules.catchUpMovesFiles(fullCopy = full, wifiOnly = config.fullCopyWifiOnly, onWiFi = onWiFi),
            give = YourDevicesRules.catchUpMovesFiles(fullCopy = true, wifiOnly = config.fullCopyWifiOnly, onWiFi = onWiFi),
        )
    }

    fun start(context: Context, configStore: ConfigStore, scope: CoroutineScope) {
        val app = context.applicationContext
        scope.launch {
            // The defaults would let files in although "Keep everything" is off.
            configStore.loaded.first { it }
            combine(configStore.config, wifi(app)) { config, wifi -> allowed(config, wifi) }
                .distinctUntilChanged()
                // Again when the relay starts: the library may not have been loaded before.
                .combine(RelayForegroundService.relayStatus.map { it == RelayForegroundService.RelayStatus.RUNNING }.distinctUntilChanged()) { a, _ -> a }
                .collect { a ->
                    if (!HavenBridge.isLoaded) return@collect
                    runCatching { HavenBridge.setCopyFiles(a.take, a.give) }.onFailure { Log.e("CopyFiles", "the engine did not take the switch", it) }
                }
        }
    }

    private fun wifi(context: Context): Flow<Boolean> = callbackFlow {
        trySend(onWiFi(context))
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) { trySend(onWiFi(context)) }
            override fun onLost(network: Network) { trySend(false) }
        }
        val registered = runCatching { cm?.registerDefaultNetworkCallback(callback) }.isSuccess && cm != null
        awaitClose { if (registered) runCatching { cm?.unregisterNetworkCallback(callback) } }
    }.conflate().distinctUntilChanged()
}
