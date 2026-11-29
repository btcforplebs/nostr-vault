package com.nostrvault.relay

/**
 * Outbox model, relay hints (NIP-10/18/22/25/65): a tag naming a note or a
 * person also says where to find them, so another client can fetch the
 * note or reach the person without knowing their relays. The hint is the
 * person's first public outbox (kind 10002 write relay); nothing is guessed
 * when their list isn't known. The Apple twin is `NIP10ReplyTags.swift` (A-O4).
 */
object OutboxHints {

    /** [pubkey]'s first public outbox from [outboxes] (pubkey -> write relays), or null. */
    fun of(pubkey: String?, outboxes: Map<String, List<String>>): String? {
        if (pubkey.isNullOrBlank()) return null
        return outboxes[pubkey]?.firstNotNullOfOrNull(ReplyRelayHint::reachable)
    }

    /**
     * [tags] with each empty hint filled in: `p` from that person, and
     * `e`/`E`/`q` from the note's author named in the tag (NIP-10 `e` slot 4;
     * NIP-22 `e`/`E` and NIP-18 `q` slot 3). A hint already there is kept.
     * [kind] is the event's kind: a comment's (1111) `e` names its author in slot 3.
     */
    fun filled(tags: List<List<String>>, kind: Int, outboxes: Map<String, List<String>>): List<List<String>> =
        tags.map { fill(it, kind, outboxes) }

    private fun fill(tag: List<String>, kind: Int, outboxes: Map<String, List<String>>): List<String> {
        if (tag.size < 2 || (tag.size >= 3 && tag[2].isNotBlank())) return tag
        val name = tag[0]
        val who = when (name) {
            "p" -> tag[1]
            "q", "E" -> tag.getOrNull(3)
            "e" -> if (kind == 1111) tag.getOrNull(3) else tag.getOrNull(4)
            else -> return tag
        }
        val hint = of(who, outboxes) ?: return tag
        return if (tag.size == 2) listOf(name, tag[1], hint) else tag.toMutableList().also { it[2] = hint }
    }
}
