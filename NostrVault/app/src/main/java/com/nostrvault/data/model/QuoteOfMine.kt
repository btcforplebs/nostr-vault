package com.nostrvault.data.model

/**
 * A note that quotes one of your posts, whether or not it tags you with
 * `p`. Primal Web quotes with only `["e", <your note>, "", "mention"]` and
 * noStrudel with only `["q", <your note>]`; the engine keeps those for the
 * account whose post they quote (haven-go inbox_quotes.go), and the Vault
 * shows them as "quoted your note". Twin of Apple's QuoteOfMine.swift.
 */
object QuoteOfMine {
    /** The ids [tags] quote: `q` tags, and on a kind 1 note `e` tags marked "mention" (NIP-10). */
    fun quotedIds(kind: Int, tags: List<List<String>>): List<String> = tags.mapNotNull { tag ->
        when {
            tag.size < 2 || tag[1].isEmpty() -> null
            tag[0] == "q" -> tag[1]
            kind == 1 && tag[0] == "e" && tag.size >= 4 && tag[3] == "mention" -> tag[1]
            else -> null
        }
    }

    /** Whether the note quotes a post [isMine] says is yours. */
    fun quotes(kind: Int, tags: List<List<String>>, isMine: (String) -> Boolean): Boolean =
        quotedIds(kind, tags).any(isMine)
}
