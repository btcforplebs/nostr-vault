package com.nostrvault.service

/**
 * A reply in a DM or multi-person DM (NIP-17): the kind 14 or 15 rumor carries
 * `["e", <parent rumor id>, ""]`. The hint is always "" because a sealed rumor
 * is on no relay. Read rule, agreed with Apple (DMReply.swift, Tory 2026-12-08):
 * an `e` marked `reply` wins, otherwise the first `e` with no marker; any other
 * marker (root, mention, …) is skipped; 64-hex ids only, lowercased; only on
 * kinds 14 and 15, so a reaction's `e` is never read as a parent.
 */
object DMReply {
    /** The tag a reply to the message whose rumor id is [parentRumorId] adds. */
    fun tag(parentRumorId: String): List<String> = listOf("e", parentRumorId.lowercase(), "")

    /** The rumor id a kind [kind] rumor with [tags] replies to, if any. */
    fun parentId(kind: Int?, tags: List<List<String>>): String? {
        if (kind != 14 && kind != 15) return null
        val es = tags.filter { it.size >= 2 && it[0] == "e" && isEventId(it[1]) }
        val marked = es.firstOrNull { it.size >= 4 && it[3] == "reply" }
        val plain = es.firstOrNull { it.size < 4 || it[3].isEmpty() }
        return (marked ?: plain)?.get(1)?.lowercase()
    }

    private fun isEventId(value: String): Boolean =
        value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
}
