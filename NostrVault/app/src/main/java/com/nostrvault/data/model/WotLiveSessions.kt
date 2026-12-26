package com.nostrvault.data.model

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.net.URI
import java.net.URLEncoder

/**
 * One live session the WOT tab's rings and live button show: a NIP-53 stream
 * (red) or a HiveTalk room (purple), with the people in it who are on your web.
 * iOS `WotLiveSession`.
 */
data class WotLiveSession(
    val id: String,
    val kind: Kind,
    val title: String,
    /** On your web only, host first for a stream. */
    val members: List<String>,
    /** Everyone in it, web or not (the list's "N here"). */
    val headcount: Int,
    /** A room's HiveTalk page; a stream's web page. */
    val link: String?,
    /** A stream the app's player can open. */
    val stream: LiveStream?,
    /** Members matched only by a short key prefix: a prefix can be ground, so the list says "Maybe". */
    val unconfirmed: Set<String> = emptySet(),
    /** Where it is, in the card's words: a stream page's host, "HiveTalk", or "Live". */
    val source: String = "Live",
) {
    enum class Kind { ROOM, STREAM }
}

/** A kind 30311 or 30312 event as a relay sent it. */
@Serializable
data class WotLiveEvent(val id: String, val pubkey: String, val createdAt: Long, val tags: List<List<String>>) {
    /** Null without a `d` tag. */
    val stream: LiveStream? get() = LiveStream.from(pubkey, createdAt, tags)
}

/** Pure parsing and matching for the live rings ([com.nostrvault.service.WotLiveLensService] fetches). iOS `WotLiveSessions`. */
object WotLiveSessions {
    /** Honey (honey.hivetalk.org) announces its rooms on beeswax; the older relay still carries some. */
    val hiveRelays = listOf("wss://beeswax.hivetalk.org", "wss://relay.hivetalk.org")
    const val HIVE_API = "https://relay.hivetalk.org/api/"

    /**
     * The only hosts a room may open. Anyone can write a 30312's `service` tag,
     * so a page on another host is never opened under a HiveTalk label.
     */
    private val hiveHosts = setOf("honey.hivetalk.org")

    /** The web page a room opens on when its 30312 has no usable `service` tag. */
    fun hiveRoomPage(name: String): String =
        "https://honey.hivetalk.org/meet/" + URLEncoder.encode(name, "UTF-8").replace("+", "%20")

    /** The session [pubkey] is in, streams first. */
    fun of(pubkey: String, sessions: List<WotLiveSession>): WotLiveSession? =
        sessions.firstOrNull { it.kind == WotLiveSession.Kind.STREAM && pubkey in it.members }
            ?: sessions.firstOrNull { pubkey in it.members }

    // ── Streams (kind 30311) ──

    /** Whether [stream] says `live`, still holds at [now], and its host is on [web]. */
    fun isOnAir(stream: LiveStream, web: Set<String>, now: Long): Boolean =
        stream.status == "live" && stream.isOnAirAt(now) && stream.hostPubkey in web

    /**
     * Live streams whose host is on [web], from the newest event per address.
     * People are the host and every `p`. The host must be on your web: a `p` tag
     * proves nothing, so a stranger's stream must not light up your friend.
     */
    fun streams(
        events: Collection<WotLiveEvent>,
        web: Set<String>,
        blocked: Set<String>,
        now: Long,
        /** A stream's page elsewhere (zap.stream), when it names none of its own. */
        pageOf: (LiveStream) -> String? = { null },
    ): List<WotLiveSession> {
        val newest = HashMap<String, Pair<WotLiveEvent, LiveStream>>()
        for (event in events) {
            val stream = event.stream ?: continue
            val have = newest[stream.address]
            if (have == null || have.second.createdAt < stream.createdAt) newest[stream.address] = event to stream
        }
        // Last started first. Hosts announce again every minute, so the event's own time would keep swapping the rows.
        fun started(event: WotLiveEvent) = value("starts", event.tags)?.toLongOrNull() ?: 0L
        return newest.values
            .filter { (event, stream) -> isOnAir(stream, web, now) && stream.hostPubkey !in blocked && event.pubkey !in blocked }
            .sortedWith(compareByDescending<Pair<WotLiveEvent, LiveStream>> { started(it.first) }.thenByDescending { it.second.address })
            .map { (event, stream) ->
                val page = value("streaming", event.tags)?.takeIf(::isWebPage) ?: pageOf(stream)
                val people = (listOf(stream.hostPubkey) + event.tags.filter { it.size >= 2 && it[0] == "p" && isHex(it[1]) }.map { it[1] }).distinct()
                WotLiveSession(
                    id = stream.address,
                    kind = WotLiveSession.Kind.STREAM,
                    title = stream.title ?: "Live stream",
                    members = people.filter { it in web && it !in blocked },
                    headcount = people.size,
                    link = page,
                    stream = stream.takeIf { it.streamingUrl != null },
                    source = page?.let(::uri)?.host?.replace("www.", "") ?: "Live",
                )
            }
    }

    // ── Rooms (HiveTalk) ──

    /** A room's 30312: its title and page. */
    data class RoomAnnounce(val title: String, val page: String?, val status: String? = null, val createdAt: Long = 0) {
        /** Closed and private rooms are never asked about. */
        val isHidden: Boolean get() = status?.lowercase() in setOf("closed", "private")
    }

    /**
     * Rooms worth asking who is in: the [live] ones HiveTalk lists, then rooms
     * announced open within [recent], newest first. A listed room is always
     * asked about: anyone can post a 30312, so its status must not hide one.
     */
    fun roomsToAsk(live: List<String>, announces: Map<String, RoomAnnounce>, now: Long, max: Int, recent: Long = 24 * 60 * 60): List<String> {
        val announced = announces.entries.filter { !it.value.isHidden && it.value.createdAt >= now - recent }
            .sortedByDescending { it.value.createdAt }.map { it.key }
        return (live + announced).distinct().take(max)
    }

    /** Room name to announcement, newest 30312 per room. */
    fun announces(events: Collection<WotLiveEvent>): Map<String, RoomAnnounce> {
        val out = HashMap<String, RoomAnnounce>()
        for (event in events) {
            val room = value("room", event.tags) ?: continue
            val have = out[room]
            if (have != null && have.createdAt >= event.createdAt) continue
            out[room] = RoomAnnounce(
                title = value("summary", event.tags) ?: room,
                page = value("service", event.tags)?.takeIf(::isHivePage),
                status = value("status", event.tags),
                createdAt = event.createdAt,
            )
        }
        return out
    }

    /** Names of the rooms `/api/list-rooms` says are running now. */
    fun roomNames(listRooms: String): List<String> {
        val json = parse(listRooms)
        val rows = json as? JsonArray ?: (json as? JsonObject)?.get("rooms") as? JsonArray ?: return emptyList()
        return rows.mapNotNull { row ->
            text(row) ?: (row as? JsonObject)?.let { text(it["name"] ?: it["roomName"] ?: it["room_name"]) }
        }.filter { it.isNotEmpty() && !it.startsWith("hw_") }
    }

    /**
     * A room's people from `/api/list-users`: a full hex key when a row has one
     * (a `pubkey` attribute, metadata, or an npub), else the identity's hex
     * prefix. Honey's rows carry only that, the first 8 characters. Guests with
     * a plain name are skipped.
     */
    fun pubkeys(listUsers: String, decodeNpub: (String) -> String?): List<String> {
        val json = parse(listUsers)
        val rows = json as? JsonArray ?: (json as? JsonObject)?.let { it["participants"] ?: it["users"] } as? JsonArray ?: return emptyList()
        return rows.mapNotNull { row ->
            val user = row as? JsonObject ?: return@mapNotNull null
            val meta = text(user["metadata"])?.let(::parse) as? JsonObject
            val identity = text(user["identity"])
            listOf(text(user["pubkey"]), text((user["attributes"] as? JsonObject)?.get("pubkey")), text(meta?.get("pubkey")), text(meta?.get("npub")), identity)
                .firstNotNullOfOrNull { hexKey(it, decodeNpub) }
                ?: identity?.trim()?.takeIf { id -> id.length in 8..63 && id.all { it in '0'..'9' || it in 'a'..'f' } }
        }.distinct()
    }

    /** A room with at least one person on your web. A prefix counts only when exactly one person there has it. */
    fun room(name: String, people: List<String>, announce: RoomAnnounce?, web: PrefixIndex, blocked: Set<String>): WotLiveSession? {
        val members = LinkedHashSet<String>()
        val unconfirmed = HashSet<String>()
        for (id in people) {
            val key = web.resolve(id)?.takeIf { it !in blocked } ?: continue
            // A row with the whole key settles one matched by its prefix.
            if (id.length == 64) unconfirmed -= key else if (key !in members) unconfirmed += key
            members += key
        }
        if (members.isEmpty()) return null
        return WotLiveSession(
            id = "hive:$name", kind = WotLiveSession.Kind.ROOM, title = name, members = members.toList(),
            headcount = people.size, link = announce?.page ?: hiveRoomPage(name), stream = null, unconfirmed = unconfirmed,
            source = "HiveTalk",
        )
    }

    /** Your web by the first 8 characters of each key, built once per web. */
    class PrefixIndex(web: Set<String>) {
        private val keys = web.groupBy { it.take(PREFIX) }

        /** The full key [id] stands for: itself, or the one key with that prefix. Null when none or several match. */
        fun resolve(id: String): String? = keys[id.take(PREFIX)]?.filter { it.startsWith(id) }?.singleOrNull()
    }

    // ── Helpers ──

    private const val PREFIX = 8

    fun value(name: String, tags: List<List<String>>): String? =
        tags.firstOrNull { it.size >= 2 && it[0] == name }?.get(1)?.trim()?.takeIf { it.isNotEmpty() }

    private fun parse(text: String): JsonElement? = runCatching { Json.parseToJsonElement(text) }.getOrNull()

    private fun text(element: JsonElement?): String? = (element as? JsonPrimitive)?.takeIf { it.isString }?.content

    private fun isHex(s: String) = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }

    private fun hexKey(s: String?, decodeNpub: (String) -> String?): String? {
        val t = s?.trim()?.lowercase() ?: return null
        return if (isHex(t)) t else if (t.startsWith("npub1")) decodeNpub(t) else null
    }

    private fun uri(url: String): URI? = runCatching { URI(url) }.getOrNull()

    private fun isHivePage(url: String): Boolean =
        uri(url)?.let { it.scheme?.lowercase() == "https" && it.host?.lowercase() in hiveHosts } == true

    private fun isWebPage(url: String): Boolean =
        uri(url)?.let { it.scheme?.lowercase() in setOf("http", "https") && !it.host.isNullOrEmpty() } == true
}
