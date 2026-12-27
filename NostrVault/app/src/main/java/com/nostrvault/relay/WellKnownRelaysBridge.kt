package com.nostrvault.relay

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * "Check well-known relays for messages", which the engine keeps (WellKnownRelaysC and SetWellKnownRelaysC,
 * haven-go/extra_relays_cshared.go). Both read or write a small file: call them off the main thread.
 */
object WellKnownRelaysBridge {
    /** [on] means nothing until [ready]: the engine doesn't know its data folder before that. */
    @Serializable
    data class State(val on: Boolean = false, val ready: Boolean = false, val relays: List<String> = emptyList())

    /** What the engine says, or null when it can't be asked. */
    fun read(): State? = if (HavenBridge.isLoaded) runCatching { parse(readNative()) }.getOrNull() else null

    /** True when it was saved. */
    fun set(on: Boolean): Boolean = HavenBridge.isLoaded && runCatching { setNative(on) }.getOrDefault(false)

    internal fun parse(json: String?): State? = json?.let { runCatching { lenient.decodeFromString<State>(it) }.getOrNull() }

    private val lenient = Json { ignoreUnknownKeys = true }

    private external fun readNative(): String?
    private external fun setNative(on: Boolean): Boolean
}
