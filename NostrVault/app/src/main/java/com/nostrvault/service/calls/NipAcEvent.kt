package com.nostrvault.service.calls

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.Json

/**
 * NIP-AC call signals (nips #2301): kinds 25050-25055, each signed by the account and carried in an
 * ephemeral kind 21059 gift wrap ([CallWrap]). This file only builds tags and reads signed events;
 * nothing here touches a key or a socket. Twin of Apple `Services/Calls/NIPACEvent.swift` and web
 * `src/net/calls/nipac.js`.
 */
enum class NipAcKind(val kind: Int, val alt: String) {
    OFFER(25050, "WebRTC call offer"),
    ANSWER(25051, "WebRTC call answer"),
    ICE(25052, "WebRTC ICE candidate"),
    HANGUP(25053, "WebRTC call hangup"),
    REJECT(25054, "WebRTC call rejection"),
    RENEGOTIATE(25055, "WebRTC call renegotiation"),
    ;

    companion object {
        fun of(kind: Int): NipAcKind? = entries.firstOrNull { it.kind == kind }
    }
}

enum class CallType(val tag: String) {
    VOICE("voice"),
    VIDEO("video"),
    ;

    companion object {
        fun of(tag: String?): CallType? = entries.firstOrNull { it.tag == tag }
    }
}

/**
 * The optional `["fips", <device npub>, <device sig>]` tag an NV app adds to its offer and answer
 * (RESEARCH/NV_CALLS_NIP_AC_PLAN_2026_11_30.md §1). Other NIP-AC apps ignore it. Read here, but the
 * FIPS path stays switched off ([CallSettings.fipsPathEnabled]) until the engine's call grants land,
 * so nothing acts on it yet.
 */
data class FipsCallTag(val deviceNpub: String, val deviceSig: String)

/** One NIP-AC signal, as read from a signed inner event. */
data class NipAcSignal(
    val id: String,
    val kind: NipAcKind,
    val sender: String,
    /** Every `p` tag. One for a two-person call; more is a group call, which v1 does not join. */
    val recipients: List<String>,
    val callId: String,
    val createdAt: Long,
    val content: String,
    /** Only on an offer. */
    val callType: CallType? = null,
    val fips: FipsCallTag? = null,
) {
    val isGroup: Boolean get() = recipients.size > 1
}

object NipAcEvent {
    const val WRAP_KIND = 21059

    /**
     * The tags for a signal to [recipient]. [callType] only on an offer (E1, E2). [fips] only on an
     * offer or answer, and only when the FIPS path is on.
     */
    fun tags(
        kind: NipAcKind,
        recipient: String,
        callId: String,
        callType: CallType? = null,
        fips: FipsCallTag? = null,
    ): List<List<String>> = buildList {
        add(listOf("p", recipient))
        add(listOf("call-id", callId))
        if (kind == NipAcKind.OFFER) add(listOf("call-type", (callType ?: CallType.VOICE).tag))
        add(listOf("alt", kind.alt))
        if (fips != null && (kind == NipAcKind.OFFER || kind == NipAcKind.ANSWER)) {
            add(listOf("fips", fips.deviceNpub, fips.deviceSig))
        }
    }

    /**
     * Reads a signed inner event. Null when it is not a NIP-AC kind, misses `p` or `call-id`, or an
     * offer has no known `call-type`. The signature is checked by the caller ([CallWrap.unwrap]).
     */
    fun parse(event: JsonObject): NipAcSignal? {
        val kind = event["kind"]?.jsonPrimitive?.intOrNull?.let(NipAcKind::of) ?: return null
        val id = event["id"]?.jsonPrimitive?.contentOrNull ?: return null
        val sender = event["pubkey"]?.jsonPrimitive?.contentOrNull?.takeIf { isHex64(it) } ?: return null
        val createdAt = event["created_at"]?.jsonPrimitive?.longOrNull ?: return null
        val content = event["content"]?.jsonPrimitive?.contentOrNull ?: ""
        val tags = runCatching {
            event["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" } }
        }.getOrNull() ?: return null
        val recipients = tags.filter { it.size >= 2 && it[0] == "p" && isHex64(it[1]) }.map { it[1] }.distinct()
        if (recipients.isEmpty()) return null
        val callId = tags.firstOrNull { it.size >= 2 && it[0] == "call-id" }?.get(1)?.takeIf { it.isNotBlank() } ?: return null
        val callType = tags.firstOrNull { it.size >= 2 && it[0] == "call-type" }?.get(1)?.let(CallType::of)
        if (kind == NipAcKind.OFFER && callType == null) return null
        val fips = tags.firstOrNull { it.size >= 3 && it[0] == "fips" }?.let { FipsCallTag(it[1], it[2]) }
        return NipAcSignal(id, kind, sender, recipients, callId, createdAt, content, callType, fips)
    }

    /** E17/E18: an ICE candidate as NIP-AC's JSON content; the JSON encoder escapes quotes and backslashes. */
    fun candidateContent(c: IceCandidate): String = buildJsonObject {
        put("candidate", c.candidate)
        put("sdpMid", c.sdpMid)
        put("sdpMLineIndex", c.sdpMLineIndex)
    }.toString()

    fun parseCandidate(content: String): IceCandidate? = runCatching {
        val o = Json.parseToJsonElement(content).jsonObject
        IceCandidate(
            candidate = o["candidate"]?.jsonPrimitive?.contentOrNull ?: return null,
            sdpMid = o["sdpMid"]?.jsonPrimitive?.contentOrNull,
            sdpMLineIndex = o["sdpMLineIndex"]?.jsonPrimitive?.intOrNull ?: 0,
        )
    }.getOrNull()

    fun isHex64(s: String): Boolean = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }
}

/** A WebRTC ICE candidate, free of the WebRTC library so the signaling code and its tests stay plain JVM. */
data class IceCandidate(val candidate: String, val sdpMid: String?, val sdpMLineIndex: Int)
