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
import com.nostrvault.data.model.QuoteRef
import com.nostrvault.data.model.groups.GroupKinds
import com.nostrvault.relay.HavenBridge
import com.nostrvault.util.CleanMode
import com.nostrvault.util.findAllOnce

/**
 * The words of a chat message (DM or group) with its `nostr:npub` / `nostr:nprofile` mentions
 * drawn as names. A mention of someone whose profile this device already holds is a tappable
 * `@Name`; anyone else is a short stub that does nothing, because nothing in a message may make
 * the app fetch a profile (web NoteText's dm rule). A `nostr:note1…` / `nevent1…` / `naddr1…` is
 * a short "Note" link (a group's naddr "Group", which opens the group): the note is fetched only
 * when it is tapped, and its card shows only when it is already on the device (MessageNoteCards).
 * The rest of the text is shown as written: no markdown, links or hashtags, as the bubbles always
 * were. iOS twin: MessageMentions.swift; web: net/dm-note-link.js.
 */
object MessageMentions {
    sealed class Piece {
        data class Plain(val text: String) : Piece()
        /** [pubkey] is set only when the profile is known, and then the name is tappable. */
        data class Mention(val label: String, val pubkey: String?) : Piece()
        /**
         * A note, an addressable event or a group: [link] is its `nostr:` link (lowercase), which
         * DeepLinkRouter opens. [eventId] is the hex id of a note1 / nevent1, for its card.
         */
        data class NoteLink(val label: String, val link: String, val eventId: String?) : Piece()
    }

    fun pieces(text: String, profiles: Map<String, FeedProfile>): List<Piece> {
        val source = BareNostrRefs.prefixBare(text)
        val out = mutableListOf<Piece>()
        var at = 0
        val matches = (NostrMentions.MENTION_REGEX.findAllOnce(source).map { it to true } +
            QuoteRef.REGEX.findAllOnce(source).map { it to false }).sortedBy { it.first.range.first }
        for ((match, isMention) in matches) {
            if (match.range.first < at) continue
            val identifier = match.groupValues[1]
            val piece = if (isMention) {
                val pubkey = NostrMentions.resolvePubkey(identifier)
                val name = pubkey?.let { profiles[it]?.bestName }?.takeIf { it.isNotBlank() }
                if (pubkey != null && name != null) Piece.Mention("@$name", pubkey)
                else Piece.Mention(stub(identifier), null)
            } else {
                noteLink(identifier) ?: continue // one that doesn't decode stays as written
            }
            if (match.range.first > at) out += Piece.Plain(source.substring(at, match.range.first))
            out += piece
            at = match.range.last + 1
        }
        if (at < source.length) out += Piece.Plain(source.substring(at))
        return out
    }

    /**
     * The link a `note1` / `nevent1` / `naddr1` reads as, or null when it doesn't decode (checksum
     * included) or names nothing the app can open (an naddr of a kind that isn't addressable).
     */
    fun noteLink(identifier: String): Piece.NoteLink? {
        val id = identifier.lowercase()
        val link = "nostr:$id"
        return when {
            id.startsWith("note1") -> HavenBridge.decodeNote(id)?.let { Piece.NoteLink("Note", link, it) }
            id.startsWith("nevent1") -> HavenBridge.decodeNevent(id)?.let { Piece.NoteLink("Note", link, it) }
            id.startsWith("naddr1") -> HavenBridge.decodeNaddr(id)?.let { c ->
                when {
                    c.kind == GroupKinds.METADATA -> Piece.NoteLink("Group", link, null)
                    QuoteRef.isLinkableKind(c.kind) -> Piece.NoteLink("Note", link, null)
                    else -> null
                }
            }
            else -> null
        }
    }

    /** The hex ids of the notes [text] links to by note1 / nevent1, in order, repeats dropped. */
    fun linkedNoteIds(text: String): List<String> =
        pieces(text, emptyMap()).mapNotNull { (it as? Piece.NoteLink)?.eventId }.distinct()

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
    /** A tapped "Note" / "Group" link (its `nostr:` link); the default opens it in the app. */
    onNoteLinkClick: (String) -> Unit = ::openMessageNoteLink,
) {
    val clean = CleanMode.enabled
    val currentClick by rememberUpdatedState(onProfileClick)
    val currentNoteClick by rememberUpdatedState(onNoteLinkClick)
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
                    is MessageMentions.Piece.NoteLink ->
                        withLink(LinkAnnotation.Clickable("note") { currentNoteClick(piece.link) }) {
                            withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(piece.label) }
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
