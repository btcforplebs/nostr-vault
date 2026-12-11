package com.nostrvault.fips

import com.nostrvault.data.local.ConfigStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/**
 * Publishes this device's own FIPS Node binding (mesh key only, never the account key) when [FipsNodeProbe] settles
 * on a running node and this device has a mesh key: once per launch per (node npub, mesh npub), and again with a new
 * binding when the node npub changes (the FIPS app reset or reinstalled). A phone whose mesh key is first made after
 * the FIPS app was seen (mesh turned on later) binds then, not at the next launch. Paired devices fetch it
 * ([FipsNodeBindingSync]) and haven-go's meshBoundNodes hook (#3500) lets the node key in as this device. Twin of the
 * probe sink in Apple's `FipsNodeBindings.start()`.
 */
object FipsNodeOwnBinding {
    /** The node npubs to bind: a running node while this device has a mesh npub, each pair once while it holds. */
    internal fun nodesToBind(states: Flow<FipsNodeState>, meshNpubs: Flow<String?>): Flow<String> =
        combine(states.map { (it as? FipsNodeState.Running)?.npub }, meshNpubs) { node, mesh ->
            if (node != null && mesh != null && node != mesh) node to mesh else null
        }
            .filterNotNull()
            .distinctUntilChanged()
            .map { it.first }

    /** [meshNpubs]: this device's mesh npub as the engine reports it (null before a mesh key exists). */
    fun start(scope: CoroutineScope, configStore: ConfigStore, meshNpubs: Flow<String?>) {
        scope.launch(Dispatchers.IO) {
            nodesToBind(FipsNodeProbe.state, meshNpubs).collect { node -> FipsNodeBindingSync.publishOwn(scope, configStore, node) }
        }
    }
}
