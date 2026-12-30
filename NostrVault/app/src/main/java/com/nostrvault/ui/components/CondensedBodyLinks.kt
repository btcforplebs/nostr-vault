package com.nostrvault.ui.components

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withLink

/**
 * The condensed line's body with each `@name` mention tappable, so a mention
 * opens its profile without expanding the line first (iOS
 * `CondensedMentionLinks`), and a post named without `nostr:` opens that post. A tap anywhere else still reaches the line.
 */
object CondensedBodyLinks {

    /**
     * Where each mention label sits in [text], found in order after the one
     * before it. A label the text no longer holds is skipped.
     */
    fun ranges(text: String, mentions: List<Pair<String, String>>): List<Pair<IntRange, String>> {
        val out = mutableListOf<Pair<IntRange, String>>()
        var from = 0
        for ((label, pubkey) in mentions) {
            val at = text.indexOf(label, from)
            if (at < 0) continue
            out += (at until at + label.length) to pubkey
            from = at + label.length
        }
        return out
    }

    fun build(
        text: String,
        mentions: List<Pair<String, String>>,
        tint: Color,
        onPost: (link: String) -> Unit = {},
        onProfile: (String) -> Unit,
    ): AnnotatedString = buildAnnotatedString {
        val style = TextLinkStyles(SpanStyle(color = tint))
        var cursor = 0
        for ((range, pubkey) in ranges(text, mentions)) {
            append(text.substring(cursor, range.first))
            withLink(LinkAnnotation.Clickable("profile:$pubkey", style) { if (pubkey.startsWith("nostr:")) onPost(pubkey) else onProfile(pubkey) }) {
                append(text.substring(range.first, range.last + 1))
            }
            cursor = range.last + 1
        }
        append(text.substring(cursor))
    }
}
