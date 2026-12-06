package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedProfile

/**
 * The readable `@Name` a pick from the chat's @ strip puts in the box, and the swap to
 * `nostr:nprofile1…` at Send (group chat UX item 2, RESEARCH/NV_GROUP_CHAT_UX_2026_12_05.md).
 * The box keeps a map of token -> pubkey; a token edited away is simply not found at Send, so it
 * goes out as the words typed. Port of web-vault MentionPicker.jsx `uniqueToken` /
 * `resolveMentions` (used by ChatMentions.jsx). Pure, so JVM tests run it.
 */
object ChatMentionTokens {
    /** The name a token shows: the profile's display name or name, else the start of the key. Never clean-mode masked. */
    fun nameOf(pubkey: String, profile: FeedProfile?): String =
        profile?.displayName?.takeIf { it.isNotBlank() } ?: profile?.name?.takeIf { it.isNotBlank() } ?: pubkey.take(8)

    /** "@Name" for [pubkey], unique in [map]: a second person with the same name gets "·<8 hex>". */
    fun token(name: String, pubkey: String, map: Map<String, String>): String {
        val clean = name.replace(Regex("\\s*\\n\\s*"), " ").trim()
        val base = "@" + clean.ifEmpty { pubkey.take(8) }
        if (map[base] == null || map[base] == pubkey) return base
        var candidate = "$base·${pubkey.take(8)}"
        var n = 2
        while (map[candidate] != null && map[candidate] != pubkey) candidate = "$base·${pubkey.take(8)}-${n++}"
        return candidate
    }

    /** The message with each token still in [text] as `nostr:<encode(pubkey)>`, and whose they were, in order. */
    data class Resolved(val content: String, val pubkeys: List<String>)

    /**
     * One pass over the text for every token, longest first at each spot, so "@Al" never matches inside
     * "@Al·bbbbbbbb" or "@Alice". A token counts only as a whole word: after the start or whitespace, and not
     * followed by a letter, digit, "_", a "·" suffix or a "-2" suffix. A token whose pubkey can't be encoded
     * stays as typed. Unicode classes are spelled out (no `(?U)`: ICU on Android throws, AndroidRegexFlagsGuardTest).
     */
    fun resolve(text: String, map: Map<String, String>, encode: (String) -> String?): Resolved {
        if (map.isEmpty()) return Resolved(text, emptyList())
        val tokens = map.keys.sortedByDescending { it.length }
        val re = Regex("(?<!\\S)(?:" + tokens.joinToString("|") { Regex.escape(it) } + ")(?![\\p{L}\\p{N}_·]|-\\d)")
        val pubkeys = mutableListOf<String>()
        val content = re.replace(text) { m ->
            val pk = map[m.value] ?: return@replace m.value
            val code = encode(pk) ?: return@replace m.value
            if (pk !in pubkeys) pubkeys.add(pk)
            "nostr:$code"
        }
        return Resolved(content, pubkeys)
    }

    /** Where a pick goes: [text] with [active] replaced by "[token] ", the caret after the space. */
    fun insert(text: String, active: MessageMentionQuery.Active, token: String): Pair<String, Int> =
        MessageMentionQuery.apply(text, active, "$token ")
}
