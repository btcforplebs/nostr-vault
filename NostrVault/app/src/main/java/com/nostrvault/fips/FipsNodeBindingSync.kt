package com.nostrvault.fips

import android.util.Log
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull

/**
 * FIPS Node bindings on this device ([FipsNodeBinding]): fetches My Devices' from the finder relays and keeps the
 * newest checked one each in `fipsMesh.nodeBindings`, which the relay's paired set and the engine's own_devices read
 * (a change restarts the engine, as any My Devices change). [publishOwn] signs and sends this device's own; Android
 * has no FIPS Node detection yet (`org.fips.client`, P5), so nothing calls it until then. Twin of Apple's
 * `FipsNodeBindings.swift`.
 */
object FipsNodeBindingSync {
    private const val TAG = "FipsNodeBinding"
    private const val FETCH_TIMEOUT_MS = 8_000L
    private val json = Json { ignoreUnknownKeys = true }

    /** On coming to the foreground, fetch again at most this often (Apple's FipsNodeBindings.refreshEvery). */
    internal const val REFRESH_EVERY_MS = 10 * 60 * 1000L

    @Volatile private var lastRefreshMs = 0L

    /** A foreground fetch is due: none yet, or the last one is [REFRESH_EVERY_MS] old. */
    internal fun dueForRefresh(lastMs: Long, nowMs: Long): Boolean = lastMs == 0L || nowMs - lastMs >= REFRESH_EVERY_MS

    /**
     * Fetches again each time My Devices changes, and on coming to the foreground at most every 10 min, so a FIPS
     * Node re-bound while the app runs is picked up (Tron L1, #3498). Call once, from [FipsMeshManager].
     */
    fun start(scope: CoroutineScope, configStore: ConfigStore) {
        scope.launch(Dispatchers.IO) {
            configStore.config
                .map { MeshEnginePlan.pairedDevices(it, MeshKeySigner.npub()) }
                .distinctUntilChanged()
                .collect { devices -> if (devices.isNotEmpty()) refresh(scope, configStore, devices) }
        }
        scope.launch(Dispatchers.Main) {
            androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.addObserver(object : androidx.lifecycle.DefaultLifecycleObserver {
                override fun onStart(owner: androidx.lifecycle.LifecycleOwner) {
                    if (!dueForRefresh(lastRefreshMs, System.currentTimeMillis())) return
                    scope.launch(Dispatchers.IO) {
                        val devices = MeshEnginePlan.pairedDevices(configStore.config.value, MeshKeySigner.npub())
                        if (devices.isNotEmpty()) refresh(scope, configStore, devices)
                    }
                }
            })
        }
    }

    /** The bindings of [devices] on the finder relays, checked; the newest per device kept. */
    suspend fun refresh(scope: CoroutineScope, configStore: ConfigStore, devices: List<String>) {
        val authors = devices.mapNotNull { HavenBridge.decodeNpub(it) }
        if (authors.isEmpty()) return
        lastRefreshMs = System.currentTimeMillis()
        val relays = configStore.config.value.fipsMesh.engineFinderRelays
        val fetched = fetch(scope, relays, authors)
        configStore.updateAsync { config ->
            val mesh = config.fipsMesh
            val listed = MeshEnginePlan.pairedDevices(config, MeshKeySigner.npub())
            val next = FipsNodeBinding.merged(mesh.nodeBindings, fetched, listed.toSet())
            if (next == mesh.nodeBindings) config else config.copy(fipsMesh = mesh.copy(nodeBindings = next))
        }
    }

    private suspend fun fetch(scope: CoroutineScope, relays: List<String>, authors: List<String>): Map<String, FipsNodeBinding.Record> {
        val subId = "nvbind-" + java.util.UUID.randomUUID().toString().take(8)
        val filter = JsonObject(mapOf(
            "kinds" to JsonArray(listOf(JsonPrimitive(FipsNodeBinding.KIND))),
            "authors" to JsonArray(authors.map { JsonPrimitive(it) }),
            "#d" to JsonArray(listOf(JsonPrimitive(FipsNodeBinding.D))),
        ))
        val req = "[\"REQ\",\"$subId\",$filter]"
        val found = java.util.concurrent.ConcurrentHashMap<String, FipsNodeBinding.Record>()
        val clients = relays.map { WebSocketClient(url = it, scope = scope) }
        try {
            val jobs = clients.map { client ->
                scope.launch(Dispatchers.IO, start = CoroutineStart.UNDISPATCHED) {
                    withTimeoutOrNull(FETCH_TIMEOUT_MS) {
                        launch(start = CoroutineStart.UNDISPATCHED) {
                            client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                            client.send(req)
                        }
                        client.connect()
                        client.messages.first { message ->
                            record(message, subId)?.let { (mesh, rec) ->
                                found.merge(mesh, rec) { a, b -> if (b.at > a.at) b else a }
                            }
                            isEose(message, subId)
                        }
                    }
                }
            }
            jobs.forEach { it.join() }
        } finally {
            clients.forEach { runCatching { it.disconnect() } }
        }
        return found
    }

    /** An `EVENT` under [subId] that is a good binding → (mesh npub, record), checked by the engine's own rules. */
    internal fun record(message: String, subId: String, check: (String, String) -> String? = HavenBridge::nodeBindingNode): Pair<String, FipsNodeBinding.Record>? {
        val array = runCatching { json.parseToJsonElement(message) as? JsonArray }.getOrNull() ?: return null
        if (array.size < 3 || (array[0] as? JsonPrimitive)?.content != "EVENT" || (array[1] as? JsonPrimitive)?.content != subId) return null
        val event = array[2] as? JsonObject ?: return null
        val pubkey = (event["pubkey"] as? JsonPrimitive)?.content ?: return null
        val at = (event["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
        val mesh = HavenBridge.encodeNpub(pubkey.lowercase()) ?: return null
        val eventJson = event.toString()
        val node = check(eventJson, mesh) ?: return null
        return mesh to FipsNodeBinding.Record(node, eventJson, at)
    }

    private fun isEose(message: String, subId: String) = message.startsWith("[\"EOSE\"") && message.contains(subId)

    /**
     * Signs this device's binding to FIPS Node's [node] with the mesh key (never the account key) when there is none
     * or the npub changed, keeps it, and sends it to the finder relays.
     */
    suspend fun publishOwn(scope: CoroutineScope, configStore: ConfigStore, node: String) {
        val mesh = MeshKeySigner.npub() ?: return
        if (node == mesh) return
        var own = configStore.config.value.fipsMesh.ownNodeBinding
        if (FipsNodeBinding.needsNewBinding(own, node)) {
            val signed = MeshKeySigner.nodeBinding(node) ?: return
            if (HavenBridge.nodeBindingNode(signed, mesh) != node) return
            val at = runCatching { (json.parseToJsonElement(signed) as JsonObject)["created_at"]?.let { (it as JsonPrimitive).longOrNull } }.getOrNull() ?: return
            own = FipsNodeBinding.Record(node, signed, at)
            configStore.updateAsync { it.copy(fipsMesh = it.fipsMesh.copy(ownNodeBinding = own)) }
        }
        val frame = "[\"EVENT\",${own!!.event}]"
        for (url in configStore.config.value.fipsMesh.engineFinderRelays) {
            val client = WebSocketClient(url = url, scope = scope)
            scope.launch(Dispatchers.IO) {
                withTimeoutOrNull(FETCH_TIMEOUT_MS) {
                    launch(start = CoroutineStart.UNDISPATCHED) {
                        client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                        client.send(frame)
                    }
                    client.connect()
                    client.messages.first { it.startsWith("[\"OK\"") }
                } ?: Log.w(TAG, "no OK for the binding from $url")
                runCatching { client.disconnect() }
            }
        }
    }
}
