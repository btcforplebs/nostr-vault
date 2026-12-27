package com.nostrvault.data.model.groups

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/**
 * A Nostr event as group code reads it, from the JSON object of an `EVENT`
 * frame. Only the fields groups use; signature checks stay in the socket layer.
 * Apple twin: `GroupWireEvent` in Models/Groups/GroupFrames.swift.
 */
data class GroupWireEvent(
    val id: String,
    val pubkey: String,
    val createdAt: Long,
    val kind: Int,
    val tags: List<List<String>>,
    val content: String,
) {
    fun firstTagValue(name: String): String? = tags.firstOrNull { it.size >= 2 && it[0] == name }?.get(1)

    companion object {
        fun of(id: String, pubkey: String, createdAt: Long, kind: Int, tags: List<List<String>>, content: String) =
            GroupWireEvent(id.lowercase(), pubkey.lowercase(), createdAt, kind, tags, content)

        /**
         * Null when a field is missing or the wrong type, or the id or pubkey
         * isn't 64 hex. Tags that aren't all strings are dropped, not the event.
         */
        fun fromJson(json: JsonObject): GroupWireEvent? {
            val id = json.string("id")?.lowercase() ?: return null
            val pubkey = json.string("pubkey")?.lowercase() ?: return null
            if (!isHex64(id) || !isHex64(pubkey)) return null
            val createdAt = (json["created_at"] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull ?: return null
            val kind = (json["kind"] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull ?: return null
            val content = json.string("content") ?: return null
            val tags = (json["tags"] as? JsonArray).orEmpty().mapNotNull { tag ->
                val arr = tag as? JsonArray ?: return@mapNotNull null
                arr.map { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content ?: return@mapNotNull null }
            }
            return GroupWireEvent(id, pubkey, createdAt, kind, tags, content)
        }

        fun isHex64(s: String): Boolean = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }

        private fun JsonObject.string(key: String): String? =
            (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
    }
}

/**
 * The REQ filters and event tags of a NIP-29 group, and what the relay's
 * answers mean. Content (`h`) and metadata (`d`) are separate filters:
 * 39000-39002 carry `d`, and asking for them by `#h` (the October Android
 * code) never loaded a single group name. Apple twin: `GroupFrames`.
 */
object GroupFrames {
    /** Chat history and live messages. */
    fun contentFilter(ref: GroupRef, limit: Int = 200, since: Long? = null, until: Long? = null): JsonObject = buildJsonObject {
        putJsonArray("kinds") { add(JsonPrimitive(GroupKinds.CHAT)) }
        putJsonArray("#h") { add(JsonPrimitive(ref.groupId)) }
        put("limit", limit)
        if (since != null) put("since", since)
        if (until != null) put("until", until)
    }

    /** The reactions to these messages of [ref], for an older page (GroupOlder). */
    fun reactionsTo(ref: GroupRef, ids: List<String>, limit: Int = 500): JsonObject = buildJsonObject {
        putJsonArray("kinds") { add(JsonPrimitive(com.nostrvault.data.model.MessageReactions.KIND)) }
        putJsonArray("#h") { add(JsonPrimitive(ref.groupId)) }
        putJsonArray("#e") { ids.forEach { add(JsonPrimitive(it)) } }
        put("limit", limit)
    }

    /**
     * Reactions (kind 7) to the group's messages, their take-backs (kind 5) and admin deletes (9005), in their own filter
     * so they never crowd out chat.
     */
    fun reactionFilter(ref: GroupRef, limit: Int = 500): JsonObject = buildJsonObject {
        putJsonArray("kinds") {
            add(JsonPrimitive(com.nostrvault.data.model.MessageReactions.KIND)); add(JsonPrimitive(5))
            // An admin deleting a message (9005), so it leaves every member's chat.
            add(JsonPrimitive(GroupAdminFrames.DELETE_EVENT))
        }
        putJsonArray("#h") { add(JsonPrimitive(ref.groupId)) }
        put("limit", limit)
    }

    /**
     * Name, admins and members (39000-39002) in one filter, and who is live in
     * the voice room (39004, group audio G4) in a second filter of the same REQ.
     * relay29 (gang) refuses a whole REQ whose filter mixes metadata kinds with
     * any other ("blocked: it's not allowed to mix metadata kinds with others",
     * filter_policy.go), which left every gang group with no name, admins or
     * members. Apple twin: GroupFrames.metadataFilters.
     */
    fun metadataFilters(ref: GroupRef): List<JsonObject> = listOf(
        buildJsonObject {
            putJsonArray("kinds") {
                add(JsonPrimitive(GroupKinds.METADATA)); add(JsonPrimitive(GroupKinds.ADMINS)); add(JsonPrimitive(GroupKinds.MEMBERS))
            }
            putJsonArray("#d") { add(JsonPrimitive(ref.groupId)) }
        },
        buildJsonObject {
            putJsonArray("kinds") { add(JsonPrimitive(GroupVoice.PARTICIPANTS_KIND)) }
            putJsonArray("#d") { add(JsonPrimitive(ref.groupId)) }
        },
    )

    /** The relay adding (9000) or removing (9001) [member], after a join or leave. */
    fun membershipFilter(ref: GroupRef, member: String, since: Long): JsonObject = buildJsonObject {
        putJsonArray("kinds") { add(JsonPrimitive(GroupKinds.PUT_USER)); add(JsonPrimitive(GroupKinds.REMOVE_USER)) }
        putJsonArray("#h") { add(JsonPrimitive(ref.groupId)) }
        putJsonArray("#p") { add(JsonPrimitive(member.lowercase())) }
        put("since", since)
    }

    /** A kind 9's tags: its `h`, then a `p` for each person it mentions (64-hex, once each). */
    fun chatTags(ref: GroupRef, mentions: List<String> = emptyList()): List<List<String>> =
        listOf(listOf("h", ref.groupId)) +
            mentions.map { it.lowercase() }.filter { GroupWireEvent.isHex64(it) }.distinct().map { listOf("p", it) }

    fun joinTags(ref: GroupRef, code: String?): List<List<String>> {
        val c = code?.trim().orEmpty()
        return if (c.isEmpty()) listOf(listOf("h", ref.groupId)) else listOf(listOf("h", ref.groupId), listOf("code", c))
    }

    fun leaveTags(ref: GroupRef): List<List<String>> = listOf(listOf("h", ref.groupId))

    /** Whether a 9000 adds [member] to [ref]'s group, or a 39002 lists them. */
    fun confirmsMember(event: GroupWireEvent, ref: GroupRef, member: String): Boolean {
        val me = member.lowercase()
        val names = event.tags.any { it.size >= 2 && it[0] == "p" && it[1].lowercase() == me }
        return when (event.kind) {
            GroupKinds.PUT_USER -> names && event.firstTagValue("h") == ref.groupId
            GroupKinds.MEMBERS -> names && event.firstTagValue("d") == ref.groupId
            else -> false
        }
    }

    /** An `OK` or `CLOSED` frame. */
    sealed class Answer {
        data class Ok(val eventId: String, val accepted: Boolean, val message: String) : Answer()
        data class Closed(val subscription: String, val message: String) : Answer()
    }

    fun answer(frame: JsonArray): Answer? {
        fun str(i: Int): String? = (frame.getOrNull(i) as? JsonPrimitive)?.takeIf { it.isString }?.content
        return when (str(0)) {
            "OK" -> {
                val id = str(1) ?: return null
                val accepted = (frame.getOrNull(2) as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull ?: return null
                Answer.Ok(id.lowercase(), accepted, str(3) ?: "")
            }
            "CLOSED" -> Answer.Closed(str(1) ?: return null, str(2) ?: "")
            else -> null
        }
    }

    /** NIP-01 `auth-required:`, as the shared responder reads it: the shared responder signs in and sends the REQ or EVENT again, so not final. */
    fun isAuthRequired(message: String): Boolean = com.nostrvault.service.AuthRequired.anywhere(message)

    /**
     * The relay's reason as a person reads it. The machine prefix
     * (`restricted:`, `blocked:`…) is dropped; an empty reason gets a sentence.
     */
    fun reason(message: String): String {
        var text = message.trim()
        val colon = text.indexOf(':')
        if (colon > 0 && text.substring(0, colon).all { it.isLetter() || it == '-' }) {
            text = text.substring(colon + 1).trim()
        }
        if (text.isEmpty()) return "The relay turned it down."
        return text.substring(0, 1).uppercase() + text.substring(1)
    }
}

/**
 * One send (a chat message, a join, a leave) to one group relay: every send
 * ends in a state you can see. Sent on `OK true`; failed with the relay's
 * reason on `OK false` or when the socket is gone; failed after [DEADLINE_MS]
 * with no answer. `OK false auth-required:` is not final the first time,
 * because the shared responder signs in and sends it again once. The DM twin
 * is DMDelivery; Apple twin `GroupSend`. Not thread-safe: one owner mutates it.
 */
class GroupSend(eventId: String) {
    sealed class State {
        object Sending : State() { override fun toString() = "Sending" }
        object Sent : State() { override fun toString() = "Sent" }
        data class Failed(val reason: String) : State()
    }

    val eventId: String = eventId.lowercase()
    var state: State = State.Sending
        private set
    private var authRetried = false

    /**
     * Feeds one relay answer. Returns the new state when this answer decided
     * it (later answers and other events' OKs return null), so the caller acts
     * once. [willResend]: the socket is signing in and will send it again
     * (RelayAuthLink.awaitsRetry); false when nobody will (a bunker account, a
     * relay outside the sign-in list), so the refusal is final.
     */
    fun record(answer: GroupFrames.Answer, willResend: Boolean = true): State? {
        if (state != State.Sending || answer !is GroupFrames.Answer.Ok || answer.eventId != eventId) return null
        when {
            // A resend of an event the relay already has is still sent.
            answer.accepted || answer.message.lowercase().startsWith("duplicate:") -> state = State.Sent
            GroupFrames.isAuthRequired(answer.message) && willResend && !authRetried -> {
                authRetried = true
                return null
            }
            else -> state = State.Failed(GroupFrames.reason(answer.message))
        }
        return state
    }

    /** No socket to send on: failed now, not a bubble that stays "sending". */
    fun disconnected(): State? {
        if (state != State.Sending) return null
        state = State.Failed(NO_CONNECTION)
        return state
    }

    fun expire(): State? {
        if (state != State.Sending) return null
        state = State.Failed(TIMED_OUT)
        return state
    }

    companion object {
        const val DEADLINE_MS = 10_000L
        const val TIMED_OUT = "The group's relay didn't answer."
        const val NO_CONNECTION = "Not connected to the group's relay."
    }
}

/**
 * A join (kind 9021): joined only once the relay both took the request and
 * added us (a 9000 naming us, or a 39002 listing us). The relay taking the
 * request alone is not membership: a closed group queues it for an admin.
 * Apple twin `GroupJoin`.
 */
class GroupJoin(eventId: String) {
    sealed class State {
        object Asking : State() { override fun toString() = "Asking" }
        /** The relay took the request; waiting for it to add us. */
        object Requested : State() { override fun toString() = "Requested" }
        object Joined : State() { override fun toString() = "Joined" }
        data class Failed(val reason: String) : State()
    }

    val send = GroupSend(eventId)
    var state: State = State.Asking
        private set
    private var memberSeen = false

    fun record(answer: GroupFrames.Answer, willResend: Boolean = true): State? {
        // NIP-01 `duplicate:` on a join is the relay saying we are already in:
        // joined, not refused. relay29 v0.5.1 says it as "blocked: already a
        // member" (khatru's default prefix), seen on the emulator in D3.
        if (state == State.Asking && answer is GroupFrames.Answer.Ok && answer.eventId == send.eventId &&
            !answer.accepted && alreadyIn(answer.message)
        ) return advance(State.Joined)
        return when (val s = send.record(answer, willResend)) {
            GroupSend.State.Sent -> advance(if (memberSeen) State.Joined else State.Requested)
            is GroupSend.State.Failed -> advance(State.Failed(s.reason))
            else -> null
        }
    }

    private fun alreadyIn(message: String): Boolean {
        val m = message.lowercase()
        return m.startsWith("duplicate:") || m.removePrefix("blocked:").trim() == "already a member"
    }

    /** The relay added us. Membership can arrive before the OK. */
    fun memberConfirmed(): State? {
        memberSeen = true
        if (state != State.Requested && !(state == State.Asking && send.state == GroupSend.State.Sent)) return null
        return advance(State.Joined)
    }

    fun disconnected(): State? {
        val s = send.disconnected() as? GroupSend.State.Failed ?: return null
        return advance(State.Failed(s.reason))
    }

    /**
     * Out of time: no answer at all is a failure; a request the relay took but
     * hasn't acted on is reported as pending, and not saved.
     */
    fun expire(): State? = when (state) {
        State.Asking -> (send.expire() as? GroupSend.State.Failed)?.let { advance(State.Failed(it.reason)) }
        State.Requested -> advance(State.Failed(PENDING))
        else -> null
    }

    private fun advance(next: State): State? {
        if (next == state) return null
        state = next
        return next
    }

    companion object {
        /** Longer than a send: the relay answers, then writes the 9000 (about 2 s on spatia-arcana.com). */
        const val DEADLINE_MS = 20_000L
        const val PENDING = "The group's relay took the request, but hasn't added you yet. An admin may need to approve it."
    }
}
