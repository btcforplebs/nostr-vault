package com.nostrvault.service

import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.service.NostrService.Companion.PROFILE_RELAYS
import com.nostrvault.service.NostrService.Companion.RELAY_LIST_TIMEOUT_MS
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import com.nostrvault.service.relayloading.EngineLoads
import com.nostrvault.service.relayloading.EngineRelayLists
import java.util.UUID

/**
 * [fetchRelayList], but it returns once every relay asked has answered (EOSE,
 * CLOSED, failed) or [timeoutMs] passed, so a profile can stop waiting for a
 * list nobody has. Returns at once when the list is already known.
 */
suspend fun NostrService.lookupRelayList(pubkey: String, timeoutMs: Long = RELAY_LIST_TIMEOUT_MS) {
    if (_relayLists.value.containsKey(pubkey) && _dmRelayLists.value.containsKey(pubkey)) return
    // The engine's directory answers for everyone else (lane D-L): batched,
    // stored, and it gives up on a missing list itself.
    if (EngineLoads.available && EngineRelayLists.others(this, listOf(pubkey)).isNotEmpty()) {
        val answered = withTimeoutOrNull(timeoutMs) { EngineRelayLists.fill(this@lookupRelayList, listOf(pubkey)) }
        if (answered != false) return // false: the engine couldn't answer, ask the relays
    }
    val subId = "relays-${UUID.randomUUID().toString().take(8)}"
    val filter = buildFilterJson(buildMap<String, Any> {
        put("kinds", listOf(10002, 10050))
        put("authors", listOf(pubkey))
        put("limit", 2)
    })
    val relays = (configStore.config.value.readRelays.take(3) + PROFILE_RELAYS)
        .distinctBy { LookupSocketPool.relayKey(it) }
        .filter { isValidRelayUrl(it) }
    coroutineScope {
        for (relayUrl in relays) {
            launch(Dispatchers.IO) {
                lookupPool.query(relayUrl, subId, listOf(filter), timeoutMs) { msg ->
                    scope.launch(Dispatchers.Default) { processRelayMessage(msg, relayUrl) }
                }
            }
        }
    }
}
