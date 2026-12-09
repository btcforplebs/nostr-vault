package com.nostrvault.data.model.groups

/**
 * Who the "in a room" bar and the room header name as talking, with their
 * faces (Logen 1ec19747): "Alice is talking", "Alice and Bob are talking",
 * "Alice, Bob and 2 others are talking". Built on the SPEAKER helper
 * ([GroupVoiceSpeakerPick]): the pick's face leads, so the bar and the folded
 * circle always agree. Everyone else who talked stays listed for the pick's
 * [GroupVoiceSpeakerPick.HOLD_MS] after their last word, because LiveKit's
 * speaking flag drops on every breath and the line must not flicker. Pure,
 * and takes `now`, so the view only wakes up at [deadline].
 * Apple twin: Models/Groups/GroupVoiceTalkers.swift (#3343); web:
 * net/voice-minimise.js talkersPick (#3346).
 */
data class GroupVoiceTalkers(
    /** The folded circle's pick: whose face leads. */
    val pick: GroupVoiceSpeakerPick.Pick = GroupVoiceSpeakerPick.NONE,
    /** Others in the room by when they last talked (elapsed ms). */
    val lastHeard: Map<String, Long> = emptyMap(),
    /** Others in the order they started talking, so the list never reorders while people take turns. */
    val order: List<String> = emptyList(),
    /** Someone besides the pick's face may be shown and is talking (for the pick's own deadline). */
    private val othersTalking: Boolean = false,
) {
    /**
     * The next state. Same inputs as [GroupVoiceSpeakerPick.next]. [me] is
     * never listed: you know when you talk. Anyone in the room may be named
     * (a name loads nothing from a stranger's host); [shows] only decides
     * whose picture may be drawn, in [faces].
     */
    fun next(speaking: List<String>, present: Set<String>, me: String?, now: Long, shows: (String) -> Boolean = { true }): GroupVoiceTalkers {
        val nextPick = GroupVoiceSpeakerPick.next(speaking, present, me, now, pick, shows)
        val self = me?.lowercase()
        val room = present.mapTo(HashSet()) { it.lowercase() }
        val heard = lastHeard.toMutableMap()
        val turns = order.toMutableList()
        for (pk in speaking.map { it.lowercase() }) {
            if (pk == self || pk !in room) continue
            heard[pk] = now
            if (pk !in turns) turns += pk
        }
        // Left the room, or quiet longer than the hold: off the list.
        val kept = heard.filter { (pk, at) -> pk in room && now - at < GroupVoiceSpeakerPick.HOLD_MS }
        return GroupVoiceTalkers(
            pick = nextPick,
            lastHeard = kept,
            order = turns.filter { it in kept },
            othersTalking = GroupVoiceSpeakerPick.candidates(speaking, present, me, shows).any { it != nextPick.shown },
        )
    }

    /** Who is named, lead first (the pick's face), then by who started first. */
    val talkers: List<String>
        get() {
            val lead = pick.shown ?: return order
            return listOf(lead) + order.filter { it != lead }
        }

    /**
     * The faces drawn, at most [MAX_FACES]: talkers whose picture may be
     * shown. Someone outside your web is named in the line but gets no face
     * of their own.
     */
    fun faces(shows: (String) -> Boolean): List<String> = talkers.filter(shows).take(MAX_FACES)

    /** When [next] could change its answer with nothing else changing, or null. */
    val deadline: Long?
        get() {
            val expiries = lastHeard.values.map { it + GroupVoiceSpeakerPick.HOLD_MS }
            return (listOfNotNull(GroupVoiceSpeakerPick.deadline(pick, othersTalking)) + expiries).minOrNull()
        }

    /**
     * The line for these talkers, or null when nobody (but maybe you) talks.
     * [name] turns a pubkey into the name to show. [short] (the narrow bar):
     * three or more read "Alice and 2 others are talking".
     */
    fun line(name: (String) -> String, short: Boolean = false): String? {
        val names = talkers.map(name)
        if (short && names.size >= 3) return "${names[0]} and ${names.size - 1} others are talking"
        return when (names.size) {
            0 -> null
            1 -> "${names[0]} is talking"
            2 -> "${names[0]} and ${names[1]} are talking"
            3 -> "${names[0]}, ${names[1]} and ${names[2]} are talking"
            else -> "${names[0]}, ${names[1]} and ${names.size - 2} others are talking"
        }
    }

    companion object {
        /** At most this many faces; the rest are counted in the line. */
        const val MAX_FACES = 3
    }
}
