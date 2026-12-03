package com.nostrvault.data.model.groups

/**
 * Who has been "active recently" in a group: everyone who posted in it within the last
 * [WINDOW_SECONDS], newest first. Derived only from messages already loaded, so it sends nothing
 * and tells nobody anything new (RESEARCH/NV_MESSAGES_PRESENCE_2026_12_03.md option 1, as Nostrord
 * does). It is "active recently", not "online": someone reading without posting never shows. Pure,
 * so JVM tests run it. Apple twin: Models/Groups/GroupActivity.swift.
 */
object GroupActivity {
    const val WINDOW_SECONDS = 10 * 60L

    /** Pubkeys that posted in [messages] since [now] − [WINDOW_SECONDS], newest first, never [me]. */
    fun activeRecently(messages: List<GroupMessage>, now: Long, me: String): List<String> {
        val since = now - WINDOW_SECONDS
        val mine = me.lowercase()
        return messages.asReversed().asSequence()
            .filter { it.createdAt in since..now + CLOCK_SLACK }
            .map { it.senderPubkey.lowercase() }
            .filter { it != mine }
            .distinct()
            .toList()
    }

    /** "Active recently · Alice, Bob", with "+N" past two names; null with nobody. */
    fun line(names: List<String>): String? = when {
        names.isEmpty() -> null
        names.size <= 2 -> "Active recently · " + names.joinToString(", ")
        else -> "Active recently · ${names[0]}, ${names[1]} +${names.size - 2}"
    }

    /** A message dated a little ahead (another device's fast clock) still counts. */
    private const val CLOCK_SLACK = 60L
}
