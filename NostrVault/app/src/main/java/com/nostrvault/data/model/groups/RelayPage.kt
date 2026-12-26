package com.nostrvault.data.model.groups

import com.nostrvault.service.groups.GroupRelayIdentity
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/*
 * What a group relay's page shows (GroupRelayScreen): its info page (NIP-11),
 * and the groups it lists. What it runs is RelayServices. Pure, so JVM tests
 * run it. Apple twin: Models/Groups/RelayPage.swift.
 */

/** The parts of a relay's NIP-11 document the page uses. */
@Serializable
data class RelayPageInfo(
    val name: String = "",
    val about: String = "",
    val icon: String = "",
    val banner: String = "",
    /** Signs the relay's groups ([GroupRelayIdentity.keyOf]). */
    val relayKey: String? = null,
    /** The document's `self`: a special feed of this relay has the same one. */
    val selfKey: String? = null,
    val nips: List<Int> = emptyList(),
    /** Lists at least one GRASP: it keeps git projects. */
    val hostsCode: Boolean = false,
    /** Runs Pyramid, the one relay whose other services can be looked up. */
    val isPyramid: Boolean = false,
) {
    val iconUrl: String? get() = https(icon)
    val bannerUrl: String? get() = https(banner)

    private fun https(url: String): String? = url.takeIf { it.lowercase().startsWith("https://") }

    companion object {
        const val PYRAMID = "https://github.com/fiatjaf/pyramid"

        /** Null when [document] isn't a JSON object. */
        fun of(document: String): RelayPageInfo? {
            val obj = runCatching { Json.parseToJsonElement(document) as? JsonObject }.getOrNull() ?: return null
            fun text(key: String) = (obj[key] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty().trim()
            return RelayPageInfo(
                name = GroupInfo.cleanName(text("name")),
                about = text("description").take(2000),
                icon = text("icon"),
                banner = text("banner"),
                relayKey = GroupRelayIdentity.keyOf(document),
                selfKey = text("self").lowercase().takeIf(GroupWireEvent::isHex64),
                nips = (obj["supported_nips"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.contentOrNull?.toIntOrNull() },
                hostsCode = !(obj["supported_grasps"] as? JsonArray).isNullOrEmpty(),
                isPyramid = text("software") == PYRAMID,
            )
        }
    }
}

/** One of the account's group relays, for "Your group relays". */
data class GroupRelay(
    val url: String,
    /** How many of its groups the account is in. */
    val joined: Int,
) {
    val line: String get() = if (joined == 1) "You're in 1 of its groups" else "You're in $joined of its groups"

    companion object {
        /** Each relay of [refs] once, in their order. */
        fun list(refs: List<GroupRef>): List<GroupRelay> = refs.groupingBy { it.relayUrl }.eachCount().map { (url, n) -> GroupRelay(url, n) }
    }
}

/** A group in the relay's own list. */
data class RelayPageGroup(
    val ref: GroupRef,
    val info: GroupInfo,
    /** Null until its 39002 came in, or when the relay hides it. */
    val members: Int? = null,
    val voice: List<String>? = null,
    /** created_at of its newest message; only ever read for an open group. */
    val lastAt: Long? = null,
) {
    companion object {
        /** Anyone can read it and join it: the only groups whose chat is asked for its last message. */
        fun isOpen(info: GroupInfo): Boolean = !info.isClosed && !info.isPrivate
    }
}

/**
 * The groups a relay lists, from its 39000, 39002 and 39004 and, for the open
 * ones, their newest message. Not thread-safe: one owner adds to it.
 */
class RelayGroupBook(private val relayUrl: String, private val relayKey: String?) {
    private val metadata = HashMap<String, GroupWireEvent>()
    private val members = HashMap<String, GroupWireEvent>()
    private val voice = HashMap<String, GroupWireEvent>()
    private val last = HashMap<String, Long>()

    private fun info(event: GroupWireEvent, id: String): GroupInfo? = GroupInfo.from(event, GroupRef(relayUrl, id))

    /** Takes one event in. The relay's own lists count only with the relay's signature. */
    fun add(event: GroupWireEvent) {
        if (event.kind == GroupKinds.CHAT) {
            val id = event.firstTagValue("h") ?: return
            val group = metadata[id]?.let { info(it, id) } ?: return
            if (RelayPageGroup.isOpen(group)) last[id] = maxOf(last[id] ?: 0L, event.createdAt)
            return
        }
        val book = when (event.kind) {
            GroupKinds.METADATA -> metadata
            GroupKinds.MEMBERS -> members
            GroupVoice.PARTICIPANTS_KIND -> voice
            else -> return
        }
        if (relayKey.isNullOrEmpty() || event.pubkey != relayKey) return
        val id = event.firstTagValue("d")?.takeIf(GroupRef::isValidId) ?: return
        val known = book[id]
        if (if (known == null) book.size < CAP else event.createdAt >= known.createdAt) book[id] = event
    }

    /**
     * The groups to list. One marked `hidden` isn't for listing: Pyramid
     * leaves a deleted group behind that way too.
     */
    fun groups(): List<RelayPageGroup> = metadata.mapNotNull { (id, event) ->
        if (event.tags.any { it.firstOrNull() == "hidden" }) return@mapNotNull null
        val info = info(event, id) ?: return@mapNotNull null
        RelayPageGroup(
            ref = info.ref,
            info = info,
            members = members[id]?.let { GroupMember.list(it, info.ref)?.size },
            voice = voice[id]?.let { GroupVoice.participants(it, info.ref, relayKey) },
            lastAt = last[id].takeIf { RelayPageGroup.isOpen(info) },
        )
    }.sortedWith(ORDER)

    companion object {
        /** Groups of one relay shown at most. */
        const val CAP = 200

        /** The most recently active first, then by name; the id settles a tie, so the order never jumps between two draws. */
        val ORDER: Comparator<RelayPageGroup> =
            compareByDescending<RelayPageGroup> { it.lastAt ?: 0L }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.info.name }.thenBy { it.ref.groupId }

        private fun all(kind: Int) = buildJsonObject { putJsonArray("kinds") { add(JsonPrimitive(kind)) }; put("limit", 500) }

        /** Every group the relay lists, and its members. */
        val LIST_FILTERS: List<JsonObject> = listOf(all(GroupKinds.METADATA), all(GroupKinds.MEMBERS))

        /** Who is in voice, in a REQ of its own ([GroupFrames.metadataFilters]). */
        val VOICE_FILTERS: List<JsonObject> = listOf(all(GroupVoice.PARTICIPANTS_KIND))

        /** The newest message of each open group in [groups], ten to a REQ. */
        fun lastFilters(groups: List<RelayPageGroup>): List<List<JsonObject>> =
            groups.filter { RelayPageGroup.isOpen(it.info) }.map { GroupFrames.contentFilter(it.ref, limit = 1) }.chunked(10)
    }
}
