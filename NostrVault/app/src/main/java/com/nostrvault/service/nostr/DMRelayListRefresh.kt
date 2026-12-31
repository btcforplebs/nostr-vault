package com.nostrvault.service

import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.service.NostrService.Companion.PROFILE_RELAYS
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** How long a message waits for a fresh look at a saved list before it goes out with what is known. */
internal const val DM_LIST_CHECK_MS = 3_000L

/** How long the lookup takes at most once none of their relays took a message. */
internal const val DM_LIST_RETRY_MS = 6_000L

/**
 * Asks relays for [pubkey]'s message relay list (kind 10050) itself, past every cache: the saved one and the engine's,
 * which keeps a list for 24 hours. The newest signed one goes in [NostrService.dmRelayBook], which keeps a newer one it
 * has. Ends when every relay answered or after [timeoutMs]; no answer changes nothing, and doesn't count as a check.
 * [pastCooldown]: someone waits on this one, so relays that lately refused a socket are tried too.
 */
internal suspend fun NostrService.refreshDMRelayList(pubkey: String, timeoutMs: Long, pastCooldown: Boolean = false) {
    val filter = """{"kinds":[10050],"authors":["$pubkey"],"limit":1}"""
    val answered = AtomicBoolean(false)
    val newest = AtomicReference<NostrEvent?>(null)
    coroutineScope {
        for (relay in dmListRelays(pubkey)) launch(Dispatchers.IO) {
            val subId = "dmrelays-${UUID.randomUUID().toString().take(8)}"
            val take: suspend (String) -> Unit = { frame ->
                signedDMRelayList(frame, pubkey)?.let { event ->
                    newest.updateAndGet { if (it == null || event.createdAt > it.createdAt) event else it }
                    answered.set(true)
                }
            }
            val outcome = if (pastCooldown) lookupPool.queryPastCooldown(relay, subId, listOf(filter), timeoutMs, take)
                else lookupPool.query(relay, subId, listOf(filter), timeoutMs, onMessage = take)
            if (outcome == LookupSocketPool.Outcome.EOSE) answered.set(true)
        }
    }
    if (!answered.get()) return
    newest.get()?.let { dmRelayBook.offer(pubkey, profileRepository.parseDMRelayListTags(it.tags), it.createdAt) }
    dmRelayBook.markChecked(pubkey, System.currentTimeMillis() / 1000)
    saveProfilesThrottled()
}

/** Who may have the newest copy: the indexes, your own relays, and the relays they post to themselves. */
private fun NostrService.dmListRelays(pubkey: String): List<String> {
    val config = configStore.config.value
    return (PROFILE_RELAYS + config.readRelays.take(6) + config.activeBlastrRelays.take(3) + DMSendRelays.theirs(outboxRelays.value[pubkey].orEmpty()))
        .distinctBy { LookupSocketPool.relayKey(it) }
        .filter { isValidRelayUrl(it) }
}

/** The kind 10050 by [pubkey] in an EVENT [frame], once its id and signature check out. */
private fun NostrService.signedDMRelayList(frame: String, pubkey: String): NostrEvent? = runCatching {
    val parts = Json.parseToJsonElement(frame) as JsonArray
    val raw = parts[2] as JsonObject
    val event = parseSignedEvent(raw.toString()) ?: return null
    event.takeIf { it.kind == 10050 && it.pubkey == pubkey && ListMerge.notAhead(it.createdAt) && VerifiedEvents.verify(raw) }
}.getOrNull()
