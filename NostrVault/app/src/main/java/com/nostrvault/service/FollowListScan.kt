package com.nostrvault.service

import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.data.remote.sendWhenOpen
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/** Scan Relays: every follow list of one account its relays still hold. It only reads. Twin of iOS `FollowListScan.swift`. */
data class FollowListScan(
    /** Whose lists [found] holds. */
    val pubkey: String = "",
    val running: Boolean = false,
    val finished: Boolean = false,
    /** Newest first, one per list. */
    val found: List<ListVersion> = emptyList(),
    val asked: Int = 0,
    val answered: Int = 0,
) {
    companion object {
        /**
         * One relay frame as a version of [pubkey]'s follow list, or null. Restore signs this list as yours and a relay
         * can send anything: only the account's own, validly signed list with someone on it counts.
         */
        fun version(frame: String, subId: String, pubkey: String, verify: (String) -> Boolean): ListVersion? {
            val parsed = Json.parseToJsonElement(frame).jsonArray
            if (parsed.size < 3 || parsed[0].jsonPrimitive.contentOrNull != "EVENT" || parsed[1].jsonPrimitive.contentOrNull != subId) return null
            val event = parsed[2].jsonObject
            if (!isOwnSignedContactList(event, pubkey, verify)) return null
            val tags = event["tags"]?.jsonArray?.map { tag -> tag.jsonArray.map { it.jsonPrimitive.contentOrNull.orEmpty() } }.orEmpty()
            if (tags.none(ContactManager::isFollowTag)) return null
            return ListVersion(
                id = event["id"]?.jsonPrimitive?.contentOrNull ?: return null,
                pubkey = pubkey,
                kind = 3,
                createdAt = event["created_at"]?.jsonPrimitive?.longOrNull ?: return null,
                tags = tags,
                content = event["content"]?.jsonPrimitive?.contentOrNull.orEmpty(),
            )
        }

        fun isEnd(frame: String, subId: String): Boolean = Json.parseToJsonElement(frame).jsonArray.let {
            it.size >= 2 && it[0].jsonPrimitive.contentOrNull == "EOSE" && it[1].jsonPrimitive.contentOrNull == subId
        }
    }
}

/** The relays Scan Relays asks: the vault, then the ones the active account reads from and writes to. */
internal fun FeedService.followScanRelays(): List<String> {
    val config = configStore.config.value
    return (listOfNotNull(config.nostrURL) + config.inboxRelays.orEmpty() + config.activeBlastrRelays).distinct().take(6)
}

/** Asks [relays] for every follow list of [pubkey]; done once all answered or the time is up. */
internal suspend fun FeedService.scanFollowLists(pubkey: String, relays: List<String>): FollowListScan {
    val found = ConcurrentHashMap<String, ListVersion>()
    val answered = coroutineScope {
        relays.map { url -> async(Dispatchers.IO) { askFollowLists(url, pubkey, found) } }.awaitAll().count { it }
    }
    return FollowListScan(pubkey, finished = true, found = found.values.sortedWith(ListHistory.newerFirst), asked = relays.size, answered = answered)
}

/** Whether [url] answered in full; what it has goes to [found]. */
private suspend fun FeedService.askFollowLists(url: String, pubkey: String, found: MutableMap<String, ListVersion>): Boolean {
    val client = WebSocketClient(
        url = url,
        scope = scope,
        trustLocalhost = url.contains("localhost") || url.contains("127.0.0.1"),
        answersAuth = true,
    )
    val subId = "k3scan-${UUID.randomUUID().toString().take(8)}"
    val end = CompletableDeferred<Unit>()
    // Parsed off Main: a kind 3 can be hundreds of KB. The frames come in order, so the end is after every list.
    val collector = scope.launch(processingDispatcher) {
        client.messages.collect { frame ->
            runCatching {
                if (FollowListScan.isEnd(frame, subId)) end.complete(Unit)
                else FollowListScan.version(frame, subId, pubkey, HavenBridge::verifyEvent)?.let { found[it.id] = it }
            }
        }
    }
    val asking = client.sendWhenOpen(scope, listOf("[\"REQ\",\"$subId\",{\"kinds\":[3],\"authors\":[\"$pubkey\"]}]"))
    // Cancelled mid-scan (the page closed, or another account), the socket and its collector still close.
    try {
        client.connect()
        return withTimeoutOrNull(FeedService.CONTACT_LOAD_TIMEOUT_MS) { end.await() } != null
    } finally {
        asking.cancel()
        collector.cancel()
        client.disconnect()
    }
}
