package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.model.DMRoom
import com.nostrvault.data.model.MessageReaction
import com.nostrvault.data.model.MessageReactions
import com.nostrvault.service.DMService.Companion.TAG
import com.nostrvault.util.NostrEventId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

/*
 * Reactions in DMs (NIP-17 + NIP-25). A reaction is a kind 7 rumor sealed and gift-wrapped to every
 * member and to yourself exactly like a message, with the room's `p` set (otherwise NIP-17 files it
 * in another chat), `e` = the message's rumor id, and `k` = its kind. Taking one back is a sealed
 * kind 5 naming the reaction's rumor id. Neither is ever a bubble or an alert.
 */

/**
 * A sealed kind 7 or kind 5 from [senderPubkey], already checked against its seal: filed under the
 * chat a message with these `p` tags would be (DMRoom), in the inbox of [me].
 * @return false when the account changed since [generation]: nothing was filed.
 */
internal fun DMService.receiveDMReaction(rumorObj: JsonObject, senderPubkey: String, me: String, generation: Int): Boolean {
    val current = { switchGeneration == generation }
    val tags = rumorObj["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" } } ?: return true
    val pTags = tags.filter { it.size >= 2 && it[0] == "p" }.map { it[1] }
    if (senderPubkey == me && pTags.isEmpty()) return true
    val room = DMRoom.id(senderPubkey, pTags, me)
    val kind = rumorObj["kind"]?.jsonPrimitive?.intOrNull
    if (kind == DELETE_KIND) {
        return reactions.remove(room, senderPubkey, tags.filter { it.size >= 2 && it[0] == "e" }.map { it[1].lowercase() }, current)
    }
    val reaction = MessageReactions.from(
        kind = MessageReactions.KIND,
        id = NostrEventId.of(rumorObj) ?: return true,
        pubkey = senderPubkey,
        content = rumorObj["content"]?.jsonPrimitive?.contentOrNull ?: return true,
        tags = tags,
        createdAt = rumorObj["created_at"]?.jsonPrimitive?.longOrNull ?: return true,
    ) ?: return true
    return reactions.add(room, reaction, current)
}

/**
 * Reacts to [message] in chat [roomId] with [content] (an emoji, or a custom emoji's `:shortcode:`
 * with its NIP-30 [emojiTag]). Shown at once; taken back off the bubble if no member's relay took
 * it. Null when it went out, else why not.
 */
suspend fun DMService.sendDMReaction(roomId: String, message: DMMessage, content: String, emojiTag: List<String>? = null): String? {
    val target = message.rumorId ?: return "This message is too old to react to."
    val kindTag = listOf("k", if (com.nostrvault.service.DMFile.isFileLink(message.content)) "15" else "14")
    val tags = listOf(listOf("e", target), kindTag) + listOfNotNull(emojiTag)
    val me = nostrService.activeHexPubkey
    val at = System.currentTimeMillis() / 1000
    val rumor = DMReactionRumor.of(roomId, me, MessageReactions.KIND, tags, at) ?: return CANT_SEND
    val id = rumor.id(me, rumor.firstRecipient(roomId, me), content) ?: return CANT_SEND
    val reaction = MessageReaction(id, target, me, content.trim(), emojiTag?.getOrNull(2), at)
    val generation = switchGeneration
    val current = { switchGeneration == generation }
    reactions.addOwn(roomId, reaction, current)
    val why = sendSealed(roomId, rumor, content)
    if (why != null) reactions.remove(roomId, me, listOf(id), current)
    return why
}

/** Takes back your [reaction] in chat [roomId] with a sealed kind 5. Null when it went out, else why not. */
suspend fun DMService.removeDMReaction(roomId: String, reaction: MessageReaction): String? {
    val me = nostrService.activeHexPubkey
    if (reaction.pubkey != me) return null
    val tags = listOf(listOf("e", reaction.id), listOf("k", MessageReactions.KIND.toString()))
    val rumor = DMReactionRumor.of(roomId, me, DELETE_KIND, tags, System.currentTimeMillis() / 1000) ?: return CANT_SEND
    val generation = switchGeneration
    val current = { switchGeneration == generation }
    reactions.remove(roomId, me, listOf(reaction.id), current)
    val why = sendSealed(roomId, rumor, "")
    if (why != null) reactions.addOwn(roomId, reaction, current)
    return why
}

/**
 * Seals [rumor] to every member of [roomId] and to yourself, and sends each copy to its owner's DM
 * relays. Null once every member's relays took theirs, else why not. Your own copy goes to your DM
 * relays and the vault, so your other devices see it.
 */
private suspend fun DMService.sendSealed(roomId: String, rumor: DMRumor, content: String): String? = withContext(Dispatchers.IO) {
    val generation = switchGeneration
    val me = nostrService.activeHexPubkey
    val members = if (DMRoom.isRoom(roomId)) DMRoom.sendMembers(roomId, me) ?: return@withContext CANT_SEND else listOf(roomId)
    try {
        val wraps = LinkedHashMap<String, String>()
        // One at a time: a bunker or Amber gets one request at once.
        for (m in members) wraps[m] = sealRoomCopy(content, me, m, m, rumor) ?: return@withContext NOT_SEALED
        val self = sealRoomCopy(content, me, members[0], me, rumor) ?: return@withContext NOT_SEALED
        if (switchGeneration != generation) return@withContext "You switched accounts."
        wrapId(self)?.let { seenGiftWrapIds.add(it) }
        val relays = roomRelays(members)
        if (switchGeneration != generation) return@withContext "You switched accounts."
        val missed = members.filterNot { m -> reach(wraps.getValue(m), m, relays[m].orEmpty(), me).taken }
        if (missed.isNotEmpty()) return@withContext "It didn't reach them."
        if (configStore.config.value.localRelayURL("chat") != null) inboxClient?.send("[\"EVENT\",$self]")
        for (url in ownDMInboxRelays(me)) scope.launch { publishDM(self, url, me) }
        null
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        Log.w(TAG, "DM reaction not sent: ${e.message}")
        e.message ?: CANT_SEND
    }
}

private const val DELETE_KIND = 5
private const val CANT_SEND = "This chat can't be reacted to."
private const val NOT_SEALED = "Your signer could not seal this."

/** The rumor a DM reaction or its undo goes out as: the room's `p` set, so it files under the same chat. */
internal object DMReactionRumor {
    fun of(roomId: String, me: String, kind: Int, tags: List<List<String>>, at: Long): DMRumor? {
        val to = if (DMRoom.isRoom(roomId)) DMRoom.sendMembers(roomId, me) ?: return null else emptyList()
        return DMRumor(kind = kind, fileTags = tags, to = to, at = at)
    }
}

/** Who a 1:1 rumor names in its `p` (a room's rumor names every member whatever this is). */
internal fun DMRumor.firstRecipient(roomId: String, me: String): String =
    if (DMRoom.isRoom(roomId)) DMRoom.sendMembers(roomId, me)?.firstOrNull() ?: roomId else roomId
