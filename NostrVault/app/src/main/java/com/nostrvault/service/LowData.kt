package com.nostrvault.service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.MediaPolicy
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

@EntryPoint
@InstallIn(SingletonComponent::class)
interface LowDataEntryPoint {
    fun configStore(): ConfigStore
}

/**
 * Whether Low data is on now ([MediaPolicy]). Settings › Feed › Low Data says
 * Auto, On or Off; Auto follows the phone: a metered network or Data Saver
 * on for this app. This is the one network watcher for media: it also tells
 * [com.nostrvault.ui.components.LiteMedia] when the link is slow. Apple twin:
 * `LightMediaMode.lowData`.
 */
object LowData {
    /** Below this the link counts as slow (about 3G). */
    const val SLOW_KBPS = 2_000

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val _constrained = MutableStateFlow(false)
    private val _slowLink = MutableStateFlow(false)
    private val mode = MutableStateFlow(MediaPolicy.LowDataMode.AUTO)

    /** The phone says to save data: metered network or Data Saver. */
    val constrained: StateFlow<Boolean> = _constrained.asStateFlow()

    /** A known downstream estimate under [SLOW_KBPS]. */
    val slowLink: StateFlow<Boolean> = _slowLink.asStateFlow()

    /** Low data is on: the switch says On, or Auto on a constrained network. */
    val on: StateFlow<Boolean> = combine(mode, _constrained) { m, c -> MediaPolicy.lowDataOn(m, c) }
        .stateIn(scope, SharingStarted.Eagerly, false)

    /** The current value, for code outside Compose. Call [ensureStarted] first. */
    val isOn: Boolean get() = on.value

    @Volatile private var started = false

    fun isSlow(downKbps: Int): Boolean = downKbps in 1 until SLOW_KBPS

    fun isConstrained(metered: Boolean, dataSaverOn: Boolean): Boolean = metered || dataSaverOn

    /** Starts the watchers once per process. Safe to call from any thread. */
    fun ensureStarted(context: Context) {
        if (started) return
        synchronized(this) {
            if (started) return
            started = true
        }
        val app = context.applicationContext
        runCatching {
            val config = EntryPointAccessors.fromApplication(app, LowDataEntryPoint::class.java).configStore().config
            mode.value = MediaPolicy.LowDataMode.normalized(config.value.lowDataMode)
            scope.launch { config.map { MediaPolicy.LowDataMode.normalized(it.lowDataMode) }.collect { mode.value = it } }
        }
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        fun update(caps: NetworkCapabilities?) {
            val saver = cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
            val metered = caps?.let { !it.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) } ?: cm.isActiveNetworkMetered
            _constrained.value = isConstrained(metered, saver)
            _slowLink.value = isSlow(caps?.linkDownstreamBandwidthKbps ?: 0)
        }
        runCatching {
            update(cm.getNetworkCapabilities(cm.activeNetwork))
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = update(caps)
            })
            // Data Saver flips without a network change.
            ContextCompat.registerReceiver(
                app,
                object : BroadcastReceiver() {
                    override fun onReceive(c: Context, i: Intent) = update(cm.getNetworkCapabilities(cm.activeNetwork))
                },
                IntentFilter(ConnectivityManager.ACTION_RESTRICT_BACKGROUND_CHANGED),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        }
    }
}

/** True while Low data is on ([LowData]). */
@Composable
fun rememberLowData(): Boolean {
    LowData.ensureStarted(LocalContext.current)
    val on by LowData.on.collectAsState()
    return on
}
