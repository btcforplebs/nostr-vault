package com.nostrvault.service

import com.nostrvault.data.model.DMRoom
import com.nostrvault.data.model.MessageReactions
import com.nostrvault.util.NostrEventId
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

/**
 * A sealed kind 7 (DMRumorKind.REACTION) from [senderPubkey], already checked against its seal:
 * filed under the same chat a message with these `p` tags would be (DMRoom), keyed by the rumor
 * id of the message it names. Never a bubble and never an alert.
 */
internal fun DMService.receiveDMReaction(rumorObj: JsonObject, senderPubkey: String) {
    val tags = rumorObj["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" } } ?: return
    val me = nostrService.activeHexPubkey
    val pTags = tags.filter { it.size >= 2 && it[0] == "p" }.map { it[1] }
    if (senderPubkey == me && pTags.isEmpty()) return
    val room = DMRoom.id(senderPubkey, pTags, me)
    val reaction = MessageReactions.from(
        kind = MessageReactions.KIND,
        id = NostrEventId.of(rumorObj) ?: return,
        pubkey = senderPubkey,
        content = rumorObj["content"]?.jsonPrimitive?.contentOrNull ?: return,
        tags = tags,
        createdAt = rumorObj["created_at"]?.jsonPrimitive?.longOrNull ?: return,
    ) ?: return
    reactions.add(room, reaction)
}
