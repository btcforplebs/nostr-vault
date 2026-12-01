package com.nostrvault.service.calls

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * The key work a call needs, kept behind an interface so the wrap rules test without the Go library.
 * [AndroidCallCrypto] is the real one (local key, Amber, or a bunker).
 */
interface CallCrypto {
    /** The NIP-AC event signed by the active account, as JSON, or null when the signer won't. */
    suspend fun signInner(kind: Int, content: String, tags: List<List<String>>, userInitiated: Boolean): String?

    /** A kind 21059 for [recipient] holding [innerJson], NIP-44 encrypted under a fresh throwaway key and signed by it. */
    fun wrap(innerJson: String, recipient: String): String?

    /** NIP-44 decrypt a wrap's content with the active account's key, or null when it can't (silently). */
    suspend fun unwrapContent(content: String, wrapPubkey: String): String?

    /** Checks an event's id and signature. */
    fun verify(event: JsonObject): Boolean
}

/**
 * NIP-AC's delivery (nips #2301 "Encryption and Delivery"): the signed signal is NIP-44 encrypted
 * straight into an ephemeral kind 21059 (no seal), from a random key, `p`-tagged to the recipient.
 */
object CallWrap {
    private val json = Json { ignoreUnknownKeys = true }

    /**
     * Signs [kind] for [to] once and wraps that same event for each of [wrapFor] (the peer, and
     * ourselves for "answered elsewhere"). Null when the signer won't sign.
     */
    suspend fun build(
        crypto: CallCrypto,
        kind: NipAcKind,
        to: String,
        callId: String,
        content: String,
        callType: CallType? = null,
        wrapFor: List<String> = listOf(to),
        userInitiated: Boolean = true,
    ): Map<String, String>? {
        val inner = crypto.signInner(kind.kind, content, NipAcEvent.tags(kind, to, callId, callType), userInitiated) ?: return null
        return wrapFor.distinct().associateWith { crypto.wrap(inner, it) ?: return null }
    }

    /**
     * Opens a kind 21059 addressed to [self]. Null for anything that is not a well-formed, correctly
     * signed NIP-AC signal: a bad wrap signature, a wrap for someone else, content we can't open, or
     * an inner event whose signature doesn't check (W15).
     */
    suspend fun unwrap(crypto: CallCrypto, wrap: JsonObject, self: String): NipAcSignal? {
        if (wrap["kind"]?.jsonPrimitive?.intOrNull != NipAcEvent.WRAP_KIND) return null
        val pTags = runCatching {
            wrap["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" } }
        }.getOrNull().orEmpty().filter { it.size >= 2 && it[0] == "p" }.map { it[1] }
        if (self !in pTags) return null
        if (!crypto.verify(wrap)) return null
        val content = wrap["content"]?.jsonPrimitive?.contentOrNull ?: return null
        val wrapPubkey = wrap["pubkey"]?.jsonPrimitive?.contentOrNull ?: return null
        val innerJson = crypto.unwrapContent(content, wrapPubkey) ?: return null
        val inner = runCatching { json.parseToJsonElement(innerJson).jsonObject }.getOrNull() ?: return null
        if (!crypto.verify(inner)) return null
        return NipAcEvent.parse(inner)
    }
}
