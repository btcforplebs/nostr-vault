package com.nostrvault.ui.screens

/** The composer's "@Name" tokens back to `nostr:npub1…` at publish and draft save. Pure, so JVM tests run it. */
internal object ComposeMentionTokens {
    /**
     * One pass over [text] for every token in [map] (token -> pubkey), longest first at each spot, so
     * "@Alex" never matches inside "@Alex·bbbbbbbb", the second Alex's token. A token counts only as a
     * whole name: not followed by a letter, digit, "_" or what's left of such a suffix. One whose
     * pubkey [npub] can't encode stays as typed.
     */
    fun toNostr(text: String, map: Map<String, String>, npub: (String) -> String?): String {
        if (map.isEmpty()) return text
        val tokens = map.keys.sortedByDescending { it.length }.joinToString("|") { Regex.escape(it) }
        return Regex("(?:$tokens)(?![\\p{L}\\p{N}_]|·[0-9a-f])").replace(text) { m ->
            map[m.value]?.let(npub)?.let { "nostr:$it" } ?: m.value
        }
    }
}
