package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.NostrService.Companion.TAG
import kotlinx.serialization.json.JsonPrimitive
import java.util.concurrent.atomic.AtomicInteger

/**
 * Sends [event] and says whether a relay took it, for a composer that keeps its draft until one has. The author's
 * relays, the app's Write relays and [alsoAsk] are asked first and their answers awaited ([broadcastConfirmed]). Only
 * once one took it does it go to this phone's relay, the vault and the readers' relays ([NostrService.postEvent]):
 * this phone's relay would otherwise keep sending on its own a post the person was told didn't go out.
 * With no outside relay set, this phone's own relay is the one that has to take it.
 */
internal suspend fun NostrService.postOnceTaken(event: NostrEvent, alsoAsk: List<String> = emptyList()): Boolean {
    val outside = outsideRelays(event, alsoAsk)
    val taken = if (outside.isEmpty()) {
        configStore.config.value.nostrURL?.let { VaultPublishHandoff.storeLocally(it, event.id, serializeEvent(event)) } == true
    } else {
        broadcastConfirmed(event, outside) == BroadcastTally.Outcome.ACCEPTED
    }
    if (taken) postEvent(event) else Log.w(TAG, "kind ${event.kind} not taken by any of ${outside.size} relays")
    return taken
}

/**
 * Whether one of the relays [postOnceTaken] asked holds [event]: a relay can take an event and its answer never arrive.
 * "No" takes an answer from every one of them: a silent one may be the one that holds it. Null when that isn't known.
 */
internal suspend fun NostrService.isOnARelay(event: NostrEvent, alsoAsk: List<String> = emptyList()): Boolean? {
    val relays = outsideRelays(event, alsoAsk)
    if (relays.isEmpty()) return false
    val answered = AtomicInteger(0)
    val found = queryRawEvents(
        listOf("""{"ids":["${event.id}"],"limit":1}"""), relays, timeoutMs = 5_000L, onAnswered = { answered.incrementAndGet() },
    )
    if (found.any { (it["id"] as? JsonPrimitive)?.content == event.id }) return true
    return if (answered.get() >= relays.size) false else null
}

private suspend fun NostrService.outsideRelays(event: NostrEvent, alsoAsk: List<String>): List<String> {
    val plan = PublishTargets.plan(authorWriteRelays(event), authorBlastrRelays(event))
    return (plan.all + alsoAsk).filter { isValidRelayUrl(it) && !NostrService.isLoopbackRelay(it) }.distinct()
}
