package com.nostrvault.data.model.groups

import com.nostrvault.data.model.ReactionBurst
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * Emoji reactions inside a group voice room (voice room plan §5): a LiveKit
 * data message to the people in the room now, nothing stored, through the
 * same LiveKit server that already carries the audio. The contract is in
 * [ReactionBurst]. Pure; [com.nostrvault.service.groups.GroupVoiceService]
 * sends and receives. Web twin: `net/voice-reactions.js`.
 */
object RoomReactions {
    const val TOPIC = "nv.reaction"
    const val MAX_BYTES = 64

    /** The bytes a reaction goes out as, or null for anything that isn't one emoji. */
    fun encode(emoji: String): ByteArray? {
        val e = ReactionBurst.oneEmoji(emoji)
        if (e.isEmpty()) return null
        val bytes = JsonObject(mapOf("e" to JsonPrimitive(e))).toString().toByteArray(Charsets.UTF_8)
        return bytes.takeIf { it.size <= MAX_BYTES }
    }

    /**
     * A received packet's emoji, or null: another topic (Flotilla and others
     * ignore ours, and we theirs), over 64 bytes, not UTF-8 JSON, or not
     * exactly one emoji.
     */
    fun decode(payload: ByteArray?, topic: String?): String? {
        if (topic != TOPIC || payload == null || payload.size > MAX_BYTES) return null
        val text = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(payload)).toString()
        } catch (_: CharacterCodingException) {
            return null
        }
        val e = runCatching { Json.parseToJsonElement(text).jsonObject["e"]?.jsonPrimitive?.takeIf { it.isString }?.content }
            .getOrNull()
        return ReactionBurst.oneEmoji(e).ifEmpty { null }
    }
}
