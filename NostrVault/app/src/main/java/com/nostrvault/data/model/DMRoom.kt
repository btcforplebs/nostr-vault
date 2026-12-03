package com.nostrvault.data.model

/**
 * Which conversation a NIP-17 message belongs to. NIP-17: "the set of pubkey + p tags defines a
 * chat room". A message sent to you and two others used to land in the sender's one-to-one
 * thread, so a reply there went to the sender only and the others were silently dropped (groups
 * plan §4).
 *
 * A conversation's id is everyone in it except you. With one other person it is still their hex
 * pubkey, so every one-to-one thread keeps its id. With more, it is `room:` and their sorted
 * pubkeys joined by commas. Same ids as iOS DMRoom.swift and web net/dm-room.js.
 */
object DMRoom {
    const val PREFIX = "room:"

    /** At most this many other people in a room you send to, so a spam rumor can't start a flood of signs. */
    const val MAX_OTHERS = 25

    /**
     * Everyone in the conversation except [me]: the sender and every `p`, lowercased, sorted, once
     * each. A malformed pubkey is skipped. A note to yourself (nobody else in it) is `[me]`.
     */
    fun others(sender: String, pTags: List<String>, me: String): List<String> {
        val own = me.lowercase()
        val everyone = (listOf(sender) + pTags).map { it.lowercase() }.filter(::isHexPubkey).toSet()
        val others = (everyone - own).sorted()
        return others.ifEmpty { listOf(own) }
    }

    /** The conversation id for these people (from [others]). */
    fun id(others: List<String>): String =
        if (others.size == 1) others[0] else PREFIX + others.joinToString(",")

    /** The conversation id for a message from [sender] naming [pTags]. */
    fun id(sender: String, pTags: List<String>, me: String): String = id(others(sender, pTags, me))

    /** Whether [id] is a conversation with more than one other person. */
    fun isRoom(id: String): Boolean = id.startsWith(PREFIX)

    /** The other people in conversation [id]: the one pubkey of a one-to-one thread, or every member of a room. */
    fun members(id: String): List<String> =
        if (!isRoom(id)) listOf(id) else id.removePrefix(PREFIX).split(",").filter { it.isNotEmpty() }

    /**
     * The members a message to room [id] goes to: 64-hex only, never [me], 2 to [MAX_OTHERS]
     * people. Null when the room id doesn't hold that (it comes from a received rumor's tags).
     */
    fun sendMembers(id: String, me: String): List<String>? {
        if (!isRoom(id)) return null
        val members = members(id).map { it.lowercase() }.distinct()
        if (members.any { !isHexPubkey(it) || it == me.lowercase() }) return null
        return members.takeIf { it.size in 2..MAX_OTHERS }
    }

    /** The conversation is hidden only when everyone else in it is blocked; in a room, a blocked member's own messages are hidden instead. */
    fun isBlocked(id: String, blocked: Set<String>): Boolean =
        members(id).all { BlockedPeople.isBlocked(it, blocked) }

    fun isHexPubkey(s: String): Boolean = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
}

/**
 * Whether a message to a room got to everyone in it (iOS DMRoomDelivery.swift): each member's
 * relays are tallied the way a one-to-one message is (sent once one of theirs takes it), and the
 * message is sent only when it got to every member. Anyone it missed is named, and Try again sends
 * to them alone, so nobody in the room is dropped without a word.
 */
object DMRoomDelivery {
    /** The members, in room order, that none of whose relays took it. */
    fun missed(members: List<String>, took: Map<String, Boolean>): List<String> =
        members.filter { took[it] != true }

    /** "Not delivered to Bob: …" / "Not delivered to Bob and 2 others: …". */
    fun text(names: List<String>, why: String): String {
        val who = when (names.size) {
            0 -> ""
            1 -> names[0]
            else -> "${names[0]} and ${names.size - 1} other${if (names.size == 2) "" else "s"}"
        }
        return "Not delivered to $who: $why"
    }

    /** The room's name in a list or title: "Alice, Bob and 2 others". */
    fun title(names: List<String>): String = when (names.size) {
        0 -> ""
        1 -> names[0]
        2 -> "${names[0]} and ${names[1]}"
        3 -> "${names[0]}, ${names[1]} and ${names[2]}"
        else -> "${names[0]}, ${names[1]} and ${names.size - 2} others"
    }
}
