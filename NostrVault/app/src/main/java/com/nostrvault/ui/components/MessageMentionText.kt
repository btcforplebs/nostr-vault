package com.nostrvault.ui.components

import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.TextUnit
import com.nostrvault.data.model.BareNostrRefs
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.util.CleanMode
import com.nostrvault.util.findAllOnce

/**
 * The words of a chat message (DM or group) with its `nostr:npub` / `nostr:nprofile` mentions
 * drawn as names. A mention of someone whose profile this device already holds is a tappable
 * `@Name`; anyone else is a short stub that does nothing, because nothing in a message may make
 * the app fetch a profile (web NoteText's dm rule). The rest of the text is shown as written: no
 * markdown, links or hashtags, as the bubbles always were.
 */
object MessageMentions {
    sealed class Piece {
        data class Plain(val text: String) : Piece()
        /** [pubkey] is set only when the profile is known, and then the name is tappable. */
        data class Mention(val label: String, val pubkey: String?) : Piece()
    }

    fun pieces(text: String, profiles: Map<String, FeedProfile>): List<Piece> {
        val source = BareNostrRefs.prefixBare(text)
        val out = mutableListOf<Piece>()
        var at = 0
        for (match in NostrMentions.MENTION_REGEX.findAllOnce(source)) {
            if (match.range.first > at) out += Piece.Plain(source.substring(at, match.range.first))
            val identifier = match.groupValues[1]
            val pubkey = NostrMentions.resolvePubkey(identifier)
            val name = pubkey?.let { profiles[it]?.bestName }?.takeIf { it.isNotBlank() }
            out += if (pubkey != null && name != null) Piece.Mention("@$name", pubkey)
                else Piece.Mention(stub(identifier), null)
            at = match.range.last + 1
        }
        if (at < source.length) out += Piece.Plain(source.substring(at))
        return out
    }

    /** "@npub1qy3…": enough to tell two strangers apart, never the whole key. */
    fun stub(identifier: String): String = "@${identifier.take(10)}…"
}

/** [MessageMentions] drawn in a bubble. The caller wraps it in its own SelectionContainer. */
@Composable
fun MessageMentionText(
    text: String,
    profiles: Map<String, FeedProfile>,
    color: Color,
    fontSize: TextUnit,
    lineHeight: TextUnit = TextUnit.Unspecified,
    onProfileClick: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val clean = CleanMode.enabled
    val currentClick by rememberUpdatedState(onProfileClick)
    val annotated = remember(text, profiles, clean) {
        buildAnnotatedString {
            for (piece in MessageMentions.pieces(text, profiles)) {
                when (piece) {
                    is MessageMentions.Piece.Plain -> append(CleanMode.shown(piece.text))
                    is MessageMentions.Piece.Mention -> {
                        val pubkey = piece.pubkey
                        if (pubkey == null) {
                            append(piece.label)
                        } else {
                            withLink(LinkAnnotation.Clickable("profile") { currentClick(pubkey) }) {
                                withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(piece.label) }
                            }
                        }
                    }
                }
            }
        }
    }
    BasicText(
        text = annotated,
        style = TextStyle(color = color, fontSize = fontSize, lineHeight = lineHeight),
        modifier = modifier,
    )
}
