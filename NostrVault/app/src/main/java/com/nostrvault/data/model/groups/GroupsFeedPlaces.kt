package com.nostrvault.data.model.groups

import kotlinx.serialization.Serializable

/*
 * The Groups feed (Feed tab): one group relay at a time, and only what that
 * relay has. These are its rules; GroupsFeedViewModel keeps the state and
 * GroupsFeedReader reads the posts. Pure, so JVM tests run it.
 * Apple twin: Models/Groups/GroupsFeedPlace.swift.
 */

/** The buttons of the row under the bar, in their order. */
@Serializable
enum class GroupsFeedTab(val title: String) { NOTES("Notes"), MEDIA("Media"), LIVE("Live"), VOICE("Voice") }

/** What is open: one of the row's feeds, or with [feed] a special feed of the relay ("…"). */
@Serializable
data class GroupsFeedSpot(val tab: GroupsFeedTab = GroupsFeedTab.NOTES, val feed: RelayFeed? = null) {
    /** The address its posts are read at. */
    fun address(relayUrl: String): String = feed?.address(relayUrl) ?: relayUrl

    fun shows(tab: GroupsFeedTab): Boolean = feed == null && this.tab == tab
}

/**
 * Where the account last was, and what each relay turned out to have, so the
 * feed opens there with the right buttons before the relay answers. Saved per
 * account (GroupsFeedFiles).
 */
@Serializable
data class GroupsFeedPlaces(val relay: String? = null, val known: Map<String, Known> = emptyMap()) {
    @Serializable
    data class Known(
        val spot: GroupsFeedSpot? = null,
        /** Posts of these kinds came from the relay, or it has voice rooms. */
        val has: Set<GroupsFeedTab> = emptySet(),
        /** The whole relay was read and it keeps no notes. */
        val noNotes: Boolean = false,
        /** When it was last open, so the oldest is dropped first. */
        val usedAt: Long = 0,
    )

    /**
     * The relay to show: the last one while you're still on it, else the
     * first of [joined]. Null [joined]: your list isn't in yet, and the last
     * one shows meanwhile.
     */
    fun current(joined: List<String>?): String? = when {
        joined == null -> relay
        relay != null && relay in joined -> relay
        else -> joined.firstOrNull()
    }

    fun opening(url: String, spot: GroupsFeedSpot?, now: Long): GroupsFeedPlaces {
        val old = known[url] ?: Known()
        val next = known + (url to old.copy(spot = spot ?: old.spot, usedAt = now))
        return GroupsFeedPlaces(url, next.entries.sortedByDescending { it.value.usedAt }.take(CAP).associate { it.key to it.value })
    }

    /** The relay's posts so far. [complete]: that is everything it keeps. */
    fun found(notes: Boolean, media: Boolean, complete: Boolean, url: String): GroupsFeedPlaces = change(url) { old ->
        var has = old.has
        if (notes) has = has + GroupsFeedTab.NOTES else if (complete) has = has - GroupsFeedTab.NOTES
        if (media) has = has + GroupsFeedTab.MEDIA else if (complete) has = has - GroupsFeedTab.MEDIA
        old.copy(has = has, noNotes = if (notes) false else complete || old.noNotes)
    }

    /** Whether your groups on [url] have voice rooms, once all of them told. */
    fun voice(rooms: Boolean, url: String): GroupsFeedPlaces = change(url) { old ->
        old.copy(has = if (rooms) old.has + GroupsFeedTab.VOICE else old.has - GroupsFeedTab.VOICE)
    }

    private fun change(url: String, edit: (Known) -> Known): GroupsFeedPlaces {
        val old = known[url] ?: return this
        val next = edit(old)
        return if (next == old) this else copy(known = known + (url to next))
    }

    /** The feeds [url] has, for the row. [streams]: it has live video. */
    fun tabs(url: String, streams: Boolean): List<GroupsFeedTab> {
        val entry = known[url] ?: Known()
        val has = entry.has.toMutableSet()
        if (streams) has += GroupsFeedTab.LIVE else has -= GroupsFeedTab.LIVE
        // Notes stands until the relay turns out to have none, and when there is nothing else.
        if (!entry.noNotes || has.isEmpty()) has += GroupsFeedTab.NOTES
        return GroupsFeedTab.entries.filter { it in has }
    }

    /** What opens on [url]: the last one there, while the relay still has it. */
    fun spot(url: String, tabs: List<GroupsFeedTab>): GroupsFeedSpot {
        val last = known[url]?.spot
        return if (last != null && (last.feed != null || last.tab in tabs)) last
        else GroupsFeedSpot(tabs.firstOrNull() ?: GroupsFeedTab.NOTES)
    }

    companion object {
        const val CAP = 40
    }
}

/** A voice room of one of your groups on the relay. */
data class GroupsFeedRoom(val ref: GroupRef, val name: String, val picture: String?, val people: List<String>) {
    companion object {
        /** The ones with people first, then by name. */
        val ORDER: Comparator<GroupsFeedRoom> =
            compareByDescending<GroupsFeedRoom> { it.people.size }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.name }.thenBy { it.ref.groupId }
    }
}

/** Everything the bar, the row and the voice rooms draw, worked out when something changes and never while drawing. */
data class GroupsFeedPage(
    /** Null: no group relay, or not known yet ([isKnown]). */
    val relay: Relay? = null,
    /** Your relays, newest activity first. */
    val relays: List<Relay> = emptyList(),
    val spot: GroupsFeedSpot = GroupsFeedSpot(),
    val tabs: List<GroupsFeedTab> = listOf(GroupsFeedTab.NOTES),
    /** "…": the special feeds anyone may read. */
    val feeds: List<RelayFeed> = emptyList(),
    val isLive: Boolean = false,
    val rooms: List<GroupsFeedRoom> = emptyList(),
    /** Your list of groups came in, or was saved. */
    val isKnown: Boolean = false,
    /** A chat on this relay has something new. */
    val hasUnread: Boolean = false,
) {
    data class Relay(val url: String, val name: String, val icon: String?)

    val address: String? get() = relay?.let { spot.address(it.url) }
    val inVoice: Boolean get() = rooms.any { it.people.isNotEmpty() }

    fun hasDot(tab: GroupsFeedTab): Boolean = (tab == GroupsFeedTab.LIVE && isLive) || (tab == GroupsFeedTab.VOICE && inVoice)

    companion object {
        /** The special feeds "…" lists. The rest want a sign-in of their own, as on the relay's page. */
        fun feeds(answer: RelayPageAnswer?): List<RelayFeed> = answer?.feeds.orEmpty().filter { it.readers == RelayFeed.Readers.ANYONE }

        /** The relays of your groups once each, as [sorted] has them; one it doesn't know yet comes last. */
        fun relays(joined: List<String>, sorted: List<String>): List<String> {
            val mine = joined.toSet()
            return (sorted.filter { it in mine } + joined).distinct()
        }
    }
}
