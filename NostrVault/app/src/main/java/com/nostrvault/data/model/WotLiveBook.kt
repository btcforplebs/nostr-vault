package com.nostrvault.data.model

import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient

/**
 * What the WOT tab's live rings know between rounds
 * ([com.nostrvault.service.WotLiveLensService]): the newest event of each
 * stream and who was last seen in each HiveTalk room. Kept while the tab is
 * away, and on disk between launches, so live people show at once. Time still
 * ends them: a stream by [LiveStream.isOnAirAt], a room by [ROOM_FRESH].
 * iOS `WotLiveBook`. Not thread-safe; the service holds the lock.
 */
@Serializable
class WotLiveBook(
    private val streams: MutableMap<String, WotLiveEvent> = HashMap(),
    private val rooms: MutableMap<String, Room> = HashMap(),
) {
    /** [people]: keys or key prefixes, as HiveTalk lists them. */
    @Serializable
    data class Room(val people: List<String>, val seenAt: Long)

    /** Streams some relay sent this round. */
    @Transient private val heard = HashSet<String>()

    /**
     * The newest event per stream address, ended ones too: an ended event must
     * win over an older live one from a slower relay.
     */
    val streamEvents: Collection<WotLiveEvent> get() = streams.values

    /** A new round of asking: what can no longer be on air goes. */
    fun beginRound(now: Long) {
        heard.clear()
        streams.values.removeAll { it.createdAt < since(now) }
        rooms.values.removeAll { it.seenAt < now - ROOM_FRESH }
    }

    /** Takes a stream event in. True when it is news. */
    fun take(event: WotLiveEvent, now: Long): Boolean {
        val address = event.stream?.address ?: return false
        if (event.createdAt > now + LiveStream.FUTURE_SLACK_SECONDS) return false
        heard += address
        val have = streams[address]
        if (have != null && have.createdAt >= event.createdAt) return false
        streams[address] = event
        return true
    }

    /** The round is over. When every relay answered in full, a stream none of them has any more is gone; else the one that failed may still have it. */
    fun endRound(everyRelayAnswered: Boolean) {
        if (everyRelayAnswered) streams.keys.retainAll(heard)
    }

    /** The streams on air now whose host is on [web]: asked for by name each round, so a busy relay's newest can't push them out. */
    fun onAir(web: Set<String>, now: Long): List<LiveStream> =
        streams.values.mapNotNull { it.stream }.filter { WotLiveSessions.isOnAir(it, web, now) }

    /** HiveTalk's answer for one room; nobody in it takes it out. */
    fun setRoom(name: String, people: List<String>, now: Long) {
        if (people.isEmpty()) rooms.remove(name) else rooms[name] = Room(people, now)
    }

    /** HiveTalk's list came in: a room that isn't on it is over. */
    fun keepRooms(names: Set<String>) { rooms.keys.retainAll(names) }

    /** Rooms to show, name to people, fullest first. */
    fun freshRooms(now: Long): List<Pair<String, List<String>>> =
        rooms.entries.filter { it.value.seenAt >= now - ROOM_FRESH }
            .sortedWith(compareByDescending<Map.Entry<String, Room>> { it.value.people.size }.thenBy { it.key })
            .map { it.key to it.value.people }

    /** What is worth saving: who on [web] is on air, and the rooms. */
    fun toSave(web: Set<String>, now: Long): WotLiveBook {
        val onAir = onAir(web, now).mapTo(HashSet()) { it.address }
        return WotLiveBook(
            streams.filterKeysTo(onAir),
            rooms.filterTo(HashMap()) { it.value.seenAt >= now - ROOM_FRESH },
        )
    }

    private fun Map<String, WotLiveEvent>.filterKeysTo(keys: Set<String>) = filterTo(HashMap()) { it.key in keys }

    companion object {
        /** Seconds a room stands with no new answer from HiveTalk. */
        const val ROOM_FRESH = 10 * 60L

        /** A little past [LiveStream.STALE_AFTER_SECONDS]: what a round asks for. */
        fun since(now: Long): Long = now - LiveStream.STALE_AFTER_SECONDS - 60
    }
}
