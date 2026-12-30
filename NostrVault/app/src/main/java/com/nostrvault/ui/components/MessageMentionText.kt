package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MessageEmoji
import com.nostrvault.data.model.BareNostrRefs
import com.nostrvault.data.model.MessageLinks
import com.nostrvault.data.model.groups.GroupPostLinks
import com.nostrvault.service.CustomEmoji
import com.nostrvault.service.DMFile
import com.nostrvault.util.CleanMode

/**
 * The words of a chat message (DM or group) with its links ([MessageLinks]). A mention of someone
 * whose profile this device already holds is a tappable `@Name`; anyone else is a short stub that
 * does nothing, because nothing in a message may make the app fetch a profile (web NoteText's dm
 * rule). Web and group links open on a tap. The rest of the text is shown as written: no markdown
 * or hashtags, as the bubbles always were.
 */
object MessageMentions {
    sealed class Piece {
        data class Plain(val text: String) : Piece()
        /** [pubkey] is set only when the profile is known, and then the name is tappable. */
        data class Mention(val label: String, val pubkey: String?) : Piece()
        /** A web page, a group or a post named without `nostr:`: a tap opens [url]. */
        data class Link(val label: String, val url: String) : Piece()
    }

    fun pieces(text: String, profiles: Map<String, FeedProfile>): List<Piece> = pieces(MessageLinks.tokens(text), profiles)

    /** At most this many links and names in one message open something; the rest show the same words. */
    const val MAX_TAPPABLE = 200

    fun pieces(tokens: List<MessageLinks.Token>, profiles: Map<String, FeedProfile>): List<Piece> {
        var tappable = 0
        return tokens.map { token ->
            val piece = piece(token, profiles)
            when {
                piece is Piece.Link && ++tappable > MAX_TAPPABLE -> Piece.Plain(piece.label)
                piece is Piece.Mention && piece.pubkey != null && ++tappable > MAX_TAPPABLE -> piece.copy(pubkey = null)
                else -> piece
            }
        }
    }

    private fun piece(token: MessageLinks.Token, profiles: Map<String, FeedProfile>): Piece =
        when (token) {
            is MessageLinks.Token.Text -> Piece.Plain(token.text)
            // Our own share link of a profile opens it whoever it is; the tap is what fetches.
            is MessageLinks.Token.Person ->
                Piece.Mention(label(token, profiles), token.pubkey?.takeIf { token.shared || name(it, profiles) != null })
            is MessageLinks.Token.Post -> when {
                !token.plain -> Piece.Plain(token.ref.label)
                BareNostrRefs.opens(token.ref.code) -> Piece.Link(BareNostrRefs.label(token.ref.code), "nostr:${token.ref.code}")
                else -> Piece.Plain(BareNostrRefs.label(token.ref.code))
            }
            is MessageLinks.Token.Group -> Piece.Link(GroupPostLinks.label(token.invite), token.link)
            is MessageLinks.Token.Web -> Piece.Link(token.url, token.url)
            // A locked file's link opens nothing in a browser, and holds its key.
            is MessageLinks.Token.Audio -> if (DMFile.isFileLink(token.url)) Piece.Plain("Audio") else Piece.Link(token.url, token.url)
            is MessageLinks.Token.Invoice -> Piece.Plain("Lightning invoice")
            is MessageLinks.Token.Cashu -> Piece.Plain("Cashu token")
            is MessageLinks.Token.Unreadable -> Piece.Plain("${token.code.take(12)}…")
        }

    private fun name(pubkey: String, profiles: Map<String, FeedProfile>): String? =
        profiles[pubkey]?.bestName?.takeIf { it.isNotBlank() }

    /** "@Name" for someone this device knows, else their short stub. */
    fun label(person: MessageLinks.Token.Person, profiles: Map<String, FeedProfile>): String =
        person.pubkey?.let { name(it, profiles) }?.let { "@$it" } ?: stub(person.identifier)

    /** "@npub1qy3…": enough to tell two strangers apart, never the whole key. */
    fun stub(identifier: String): String = "@${identifier.take(10)}…"
}

/**
 * A message's words, and under them a card or row for each post, audio file, invoice and Cashu token ([MessageItem]). Drawing it fetches
 * nothing: a card fills from this device, or waits for a tap.
 */
@Composable
fun MessageMentionText(
    text: String,
    profiles: Map<String, FeedProfile>,
    color: Color,
    fontSize: TextUnit,
    lineHeight: TextUnit = TextUnit.Unspecified,
    onProfileClick: (String) -> Unit,
    modifier: Modifier = Modifier,
    /** Whether an invoice may be paid from here; not in a request that isn't accepted yet. */
    canPay: Boolean = false,
    /** Its custom emoji; one whose picture isn't on this device stays `:name:`. */
    emoji: List<CustomEmoji> = emptyList(),
) {
    val pictures = rememberMessageEmoji(emoji)
    val inline = remember(pictures) { messageEmojiContent(pictures) }
    val clean = CleanMode.enabled
    val currentClick by rememberUpdatedState(onProfileClick)
    val uriHandler by rememberUpdatedState(LocalUriHandler.current)
    val parsed = remember(text) { MessageLinks.parse(text) }
    val annotated = remember(parsed, profiles, clean, pictures) {
        buildAnnotatedString {
            var drawn = 0
            for (piece in MessageMentions.pieces(parsed.words, profiles)) {
                when (piece) {
                    is MessageMentions.Piece.Plain ->
                        for (run in MessageEmoji.runs(CleanMode.shown(piece.text), emoji, pictures.keys, drawn)) when (run) {
                            is CustomEmoji.Segment.Text -> append(run.text)
                            is CustomEmoji.Segment.Emoji -> {
                                drawn++
                                appendInlineContent(run.emoji.url, run.emoji.content)
                            }
                        }
                    is MessageMentions.Piece.Link ->
                        withLink(LinkAnnotation.Clickable("link") { runCatching { uriHandler.openUri(piece.url) } }) {
                            withStyle(SpanStyle(textDecoration = TextDecoration.Underline)) { append(piece.label) }
                        }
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
    val style = TextStyle(color = color, fontSize = fontSize, lineHeight = lineHeight)
    if (parsed.items.isEmpty()) {
        BasicText(text = annotated, style = style, modifier = modifier, inlineContent = inline)
        return
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (annotated.isNotEmpty()) BasicText(text = annotated, style = style, inlineContent = inline)
        for (item in parsed.items) key(MessageLinks.itemKey(item)) { MessageItem(item, profiles, canPay) }
    }
}

/** One link of a message under its words. */
@Composable
private fun MessageItem(item: MessageLinks.Token, profiles: Map<String, FeedProfile>, canPay: Boolean) {
    when (item) {
        is MessageLinks.Token.Post -> MessageCard(item.ref, profiles)
        is MessageLinks.Token.Audio -> MessageAudioRow(item.url)
        is MessageLinks.Token.Invoice -> LightningInvoiceCard(item.match, inMessage = true, canPay = canPay)
        is MessageLinks.Token.Cashu -> MessageCashuChip(item.token)
        else -> Unit
    }
}
