package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.model.DMRoom
import com.nostrvault.data.model.DMRoomDelivery
import com.nostrvault.service.DMService.Companion.MAX_SENT_SELF_WRAP_IDS
import com.nostrvault.service.DMService.Companion.TAG
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import java.util.UUID

/*
 * Sending in a room (DMRoom: a conversation with more than one other person; groups plan §4,
 * iOS DMService+RoomSending.swift, web net/dms.js).
 *
 * One rumor (kind 14, or kind 15 for a file) names every member in a `p`. It is sealed and
 * gift-wrapped once per member, plus once for your own copy, all with the same rumor time, so
 * every copy is the same rumor. All are sealed before any is published: a signer that refuses
 * halfway leaves nothing out there.
 *
 * Each member's wrap goes to that member's DM relays. The message is sent only when every member's
 * relays took it; otherwise the bubble is Not sent and names who it missed, and Try again sends the
 * same wraps (the same rumor) to those members only. Your own copy goes out only once everyone has
 * it, as for one-to-one: an earlier copy would show a half-sent message as sent on your other
 * devices. After a restart the list of who it missed is gone, so a Not sent room message offers
 * Remove only (no resendText): Try again would send to the whole room again (Tron, #2948 MUST 2).
 */

/** Seals [content] to everyone in room [roomId] and sends it (see above). */
internal suspend fun DMService.sendRoomDM(content: String, roomId: String, file: DMFileSend? = null, replyTo: String? = null) {
    val generation = switchGeneration
    val cacheKey = loadedCacheKey
    val ownHex = nostrService.activeHexPubkey
    val members = DMRoom.sendMembers(roomId, ownHex)
        ?: throw Exception("This group chat can't be sent to (at most ${DMRoom.MAX_OTHERS} people).")
    val at = maxOf(System.currentTimeMillis() / 1000, file?.notBefore ?: 0)
    val rumor = (file?.let { DMRumor.file(it.message, it.notBefore) } ?: DMRumor()).copy(to = members, at = at, replyTo = replyTo)
    val shown = file?.message?.shown ?: content
    @Suppress("NAME_SHADOWING") val content = file?.message?.content ?: content

    val optimisticId = UUID.randomUUID().toString()
    withContext(Dispatchers.Main.immediate) {
        addMessageToConversation(roomId, DMMessage(
            id = optimisticId,
            content = shown,
            timestamp = at,
            senderPubkey = ownHex,
            isFromMe = true,
            isNIP04 = false,
            sendState = DMSendState.SENDING,
            rumorId = rumor.id(ownHex, members[0], content),
            replyTo = rumor.replyTo,
            // No resendText: after a restart nobody knows whom it missed (see above).
        ))
    }

    withContext(Dispatchers.IO) {
        var publishing = false
        try {
            // Every member's copy and yours, one at a time (a bunker or Amber gets one request at once).
            val wraps = LinkedHashMap<String, String>()
            for (member in members) {
                wraps[member] = sealRoomCopy(content, ownHex, member, member, rumor)
                    ?: throw Exception("Your signer could not seal this message")
            }
            val selfEvent = sealRoomCopy(content, ownHex, members[0], ownHex, rumor)
                ?: throw Exception("Your signer could not seal your own copy")
            if (switchGeneration != generation) throw DMAccountSwitchedException()

            val relays = roomRelays(members)
            if (relays.values.all { it.isEmpty() }) throw Exception("Couldn't find a relay to reach them.")
            if (switchGeneration != generation) throw DMAccountSwitchedException()
            publishing = true
            wrapId(selfEvent)?.let { markOwnSelfWrap(cacheKey, roomId, optimisticId, it) }
            scope.launch { deliverRoom(cacheKey, roomId, optimisticId, members, wraps, relays, selfEvent, ownHex) }
        } catch (e: CancellationException) {
            if (!publishing) takeBackOptimisticSend(cacheKey, roomId, optimisticId)
            throw e
        } catch (e: Exception) {
            Log.e(TAG, "Room send failed: ${e.message}")
            if (!publishing) {
                takeBackOptimisticSend(cacheKey, roomId, optimisticId)
                throw e
            }
            setSendState(cacheKey, roomId, optimisticId, DMSendState.FAILED, e.message ?: "It didn't go out.")
        }
    }
}

/** One copy of the room's [rumor], sealed by you and wrapped to [wrapTo]. Null when the signer refused. */
internal suspend fun DMService.sealRoomCopy(
    content: String,
    ownHex: String,
    recipient: String,
    wrapTo: String,
    rumor: DMRumor,
): String? = when (dmCryptoMode()) {
    DMCrypto.AMBER -> NIP17Service.createGiftWrappedDMWithAmber(
        content = content, senderPubkey = ownHex, recipientPubkey = recipient,
        amberSignerService = amberSignerService, giftWrapRecipient = wrapTo, rumor = rumor,
    )
    DMCrypto.BUNKER -> createGiftWrappedDMWithBunker(
        content = content, senderPubkey = ownHex, recipientPubkey = recipient,
        giftWrapRecipient = wrapTo, rumor = rumor,
    )
    DMCrypto.LOCAL -> {
        val privkey = resolvePrivateKey() ?: throw Exception("No private key")
        NIP17Service.createGiftWrappedDM(
            content = content, senderSecretKey = privkey, senderPubkey = ownHex,
            recipientPubkey = recipient, giftWrapRecipient = wrapTo, rumor = rumor,
        )
    }
    DMCrypto.NONE -> throw Exception(dmUnavailableReason() ?: "No key for this account on this device")
}

/** Each member's DM relays, looked up all at once. */
internal suspend fun DMService.roomRelays(members: List<String>): Map<String, List<String>> = coroutineScope {
    members.map { m -> async { m to fetchRecipientDMRelays(m) } }.awaitAll().toMap()
}

internal fun DMService.wrapId(event: String): String? =
    runCatching { json.parseToJsonElement(event).jsonObject["id"]?.jsonPrimitive?.contentOrNull }.getOrNull()

/**
 * Your own copy [wrapId] of the bubble [id]: never decrypted again here, its relay notification
 * stays quiet, and its echo is this bubble by that id, never by its words (Tron, #2948 MUST 1).
 */
internal suspend fun DMService.markOwnSelfWrap(cacheKey: String?, counterparty: String, id: String, wrapId: String) {
    seenGiftWrapIds.add(wrapId)
    if (sentSelfWrapIds.size > MAX_SENT_SELF_WRAP_IDS) sentSelfWrapIds.clear()
    sentSelfWrapIds.add(wrapId)
    updateMessage(cacheKey, counterparty, id) { it.copy(selfWrapId = wrapId) }
}

/**
 * Each member's wrap to their relays at once; sent once every member's relays took it. [members]
 * are those still to reach (on Try again, only the ones it missed).
 */
internal suspend fun DMService.deliverRoom(
    cacheKey: String?,
    roomId: String,
    id: String,
    members: List<String>,
    wraps: Map<String, String>,
    relays: Map<String, List<String>>,
    selfEvent: String,
    ownHex: String,
) {
    val took = coroutineScope {
        members.map { m -> async { m to firstAccepted(wraps.getValue(m), relays[m].orEmpty(), ownHex) } }.awaitAll().toMap()
    }
    val missed = DMRoomDelivery.missed(members, took)
    if (missed.isNotEmpty()) {
        sendRetries[id] = {
            // Their relay lists again (one may have been fixed), the same wraps: the same rumor.
            val again = missed.associateWith { fetchRecipientDMRelays(it) }
            deliverRoom(cacheKey, roomId, id, missed, wraps, again, selfEvent, ownHex)
        }
        val first = relays[missed[0]].orEmpty()
        val why = if (first.isEmpty()) "Couldn't find a relay to reach them." else notDeliveredReason(first.size)
        val names = missed.map { nostrService.profiles.value[it]?.bestName ?: (it.take(8) + "…") }
        setSendState(cacheKey, roomId, id, DMSendState.FAILED, DMRoomDelivery.text(names, why))
        return
    }
    sendRetries.remove(id)
    setSendState(cacheKey, roomId, id, null)
    if (configStore.config.value.localRelayURL("chat") != null) {
        for (wrap in wraps.values) inboxClient?.send("[\"EVENT\",$wrap]")
        inboxClient?.send("[\"EVENT\",$selfEvent]")
    }
    for (relayUrl in ownDMInboxRelays(ownHex)) scope.launch { publishDM(selfEvent, relayUrl, ownHex) }
}

/** Changes your message [id] in the inbox that is still [cacheKey]'s (as [setSendState]). */
internal suspend fun DMService.updateMessage(
    cacheKey: String?,
    counterparty: String,
    id: String,
    change: (DMMessage) -> DMMessage,
) = withContext(Dispatchers.Main.immediate) {
    if (loadedCacheKey != cacheKey) return@withContext
    val current = _conversations.value
    val index = current.indexOfFirst { it.id == counterparty }
    if (index < 0) return@withContext
    val conv = current[index]
    val at = conv.messages.indexOfFirst { it.id == id }
    if (at < 0) return@withContext
    val messages = conv.messages.toMutableList()
    messages[at] = change(messages[at])
    _conversations.value = current.toMutableList().also { it[index] = conv.copy(messages = messages) }
    saveCachedConversations()
}
