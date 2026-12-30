package com.nostrvault.data.model

import com.nostrvault.data.model.groups.GroupPostLinks

/**
 * The posts named without `nostr:` in a text being written, and that text once
 * one of them is to be shown as the post (`PlainRefBar`). Only codes that are
 * drawn as links ([BareNostrRefs.posts]) count, so the bar never offers a
 * frame for anything else. Apple twin: `PlainPostCodes.swift`; web:
 * `net/message-refs.js` (`plainPosts`, `showPost`).
 */
object PlainPostCodes {
    /** Each code once, in the order written. */
    fun codes(text: String): List<String> = places(text).map { it.code }.distinct()

    /** [text] with `nostr:` in front of [code] wherever it stands plain. */
    fun showing(code: String, text: String): String =
        ranges(code, text).asReversed().fold(text) { out, range -> out.replaceRange(range, shown(code)) }

    /** Where each plain [code] stands in [text], an `@` before it included. */
    fun ranges(code: String, text: String): List<IntRange> = places(text).filter { it.code == code }.map { it.range }

    /** Where the cursor at [offset] in [text] stands once [code] is shown: at its place in the words. */
    fun cursor(offset: Int, code: String, text: String): Int =
        ranges(code, text).fold(offset) { at, range ->
            if (range.first < offset) at + shown(code).length - (range.last + 1 - range.first) else at
        }

    /** What stands in the text for a [code] that is shown. */
    fun shown(code: String): String = "nostr:$code"

    /** A group's code is its page, framed or not. */
    private fun places(text: String): List<BareNostrRefs.Post> =
        BareNostrRefs.posts(text).filterNot { GroupPostLinks.isGroupNaddr(it.code) }
}
