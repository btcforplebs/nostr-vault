package com.nostrvault.service

import com.nostrvault.data.local.RelaysFeedRelays
import com.nostrvault.relay.chosenRelayAddress
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext

/** One relay's answer to a strict send. */
data class RelayAnswer(val url: String, val accepted: Boolean, val message: String)

/**
 * Sends [event] to exactly [relays] and nothing else, and waits for each one's
 * OK (plan §2e, the Relays feed's post). Unlike [NostrService.postEvent] it
 * writes nothing to this phone's relay, the home vault, the Blastr relays or
 * anyone's inbox, and it has no outbox plan: only the relays named here see
 * the event. Each goes on the lookup pool's socket, which signs in (NIP-42)
 * when a relay asks. An address that isn't a relay is answered as refused,
 * never widened to another relay. The owner's own Vaults are asked to keep the
 * event and send it nowhere ([chosenRelayAddress]); the answers name every
 * relay by the address given here.
 */
suspend fun NostrService.publishOnlyTo(
    event: NostrEvent,
    relays: List<String>,
    timeoutMs: Long = 15_000,
): List<RelayAnswer> {
    val targets = relays.distinct()
    if (targets.isEmpty()) return emptyList()
    val eventJson = serializeEvent(event)
    val config = configStore.config.value
    return withContext(Dispatchers.IO) {
        coroutineScope {
            targets.map { url ->
                async {
                    if (RelaysFeedRelays.normalize(url) != url) {
                        RelayAnswer(url, false, "bad relay address")
                    } else {
                        val (ok, message) = lookupPool.publish(config.chosenRelayAddress(url), event.id, eventJson, timeoutMs)
                        RelayAnswer(url, ok, message)
                    }
                }
            }.awaitAll()
        }
    }
}
