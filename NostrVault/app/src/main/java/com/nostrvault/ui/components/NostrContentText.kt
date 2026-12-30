package com.nostrvault.ui.components

import com.nostrvault.util.ParseCache
import com.nostrvault.util.findAllOnce
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.text.ClickableText
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.BareNostrRefs
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.CustomEmoji
import com.nostrvault.ui.navigation.LocalOpenHashtag
import com.nostrvault.ui.theme.*

/**
 * Renders note content with clickable nostr: mentions, URLs, and hashtags.
 *
 * - `nostr:npub1...` / `nostr:nprofile1...` → @displayName (clickable)
 * - `nostr:note1...` / `nostr:nevent1...` → stripped (rendered as QuotedNoteCard elsewhere)
 * - `nevent1...` without `nostr:` → a short clickable link ([BareNostrRefs.posts])
 * - Bare URLs → clickable links in theme color
 * - `#hashtag` → theme-colored, opens that hashtag's feed ([LocalOpenHashtag])
 * - Media URLs → stripped (rendered as MediaPreviewRow elsewhere)
 * - [linkURLs] → stripped too, for callers that draw a LinkPreviewCard per
 *   link (#170 parity). A caller that draws no card must not pass them, or
 *   the link disappears from the note.
 *
 * [selectable] lets the text be long-pressed and selected (iOS
 * `.textSelection(.enabled)`). Mentions, links and hashtags stay tappable,
 * as link annotations rather than a tap detector that would fight the
 * selection gesture; [onPlainTextClick] is not supported in that mode.
 */
@Composable
fun NostrContentText(
    content: String,
    profiles: Map<String, FeedProfile>,
    mediaURLs: Set<String> = emptySet(),
    linkURLs: Set<String> = emptySet(),
    onProfileClick: (String) -> Unit = {},
    onPlainTextClick: (() -> Unit)? = null,
    textColor: Color = PrimaryText,
    fontSize: TextUnit = 15.sp,
    lineHeight: TextUnit = 21.sp,
    modifier: Modifier = Modifier,
    selectable: Boolean = false,
    /** The note's NIP-30 emoji: `:shortcode:` in the text draws as the image. */
    emojis: Map<String, CustomEmoji> = emptyMap(),
    /**
     * Cut a huge text at [HugeNoteClamp.MAX_CHARACTERS] with a "Show more"
     * line that taps like plain text (opens the note). On by default for the
     * feed's rows, which open the note on a plain-text tap; the opened note
     * (selectable) shows the whole text, and so does text with no tap to open.
     */
    clampLong: Boolean = !selectable && onPlainTextClick != null,
) {
    val shown = remember(content, clampLong) {
        if (clampLong) HugeNoteClamp.clamp(content) else HugeNoteClamp.Clamped(content, false)
    }
    if (!shown.clamped) {
        NostrContentTextBody(
            shown.text, profiles, mediaURLs, linkURLs, onProfileClick, onPlainTextClick,
            textColor, fontSize, lineHeight, modifier, selectable, emojis,
        )
        return
    }
    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        NostrContentTextBody(
            shown.text, profiles, mediaURLs, linkURLs, onProfileClick, onPlainTextClick,
            textColor, fontSize, lineHeight, Modifier, selectable, emojis,
        )
        val showMore = onPlainTextClick?.let { Modifier.clickable(onClick = it) } ?: Modifier
        Text(
            text = "Show more",
            color = LocalNostrVaultColors.current.primary,
            fontSize = fontSize,
            fontWeight = FontWeight.SemiBold,
            modifier = showMore,
        )
    }
}

@Composable
private fun NostrContentTextBody(
    content: String,
    profiles: Map<String, FeedProfile>,
    mediaURLs: Set<String> = emptySet(),
    linkURLs: Set<String> = emptySet(),
    onProfileClick: (String) -> Unit = {},
    onPlainTextClick: (() -> Unit)? = null,
    textColor: Color = PrimaryText,
    fontSize: TextUnit = 15.sp,
    lineHeight: TextUnit = 21.sp,
    modifier: Modifier = Modifier,
    selectable: Boolean = false,
    /** The note's NIP-30 emoji: `:shortcode:` in the text draws as the image. */
    emojis: Map<String, CustomEmoji> = emptyMap(),
) {
    val colors = LocalNostrVaultColors.current
    val uriHandler = LocalUriHandler.current
    val openHashtag = LocalOpenHashtag.current

    // Parse structure ONCE per content. The regex passes + bech32 decode
    // (resolvePubkey) are the expensive part and depend only on the text, so
    // memoize them — otherwise they re-run on every recomposition (e.g. each
    // time the global profile map updates while scrolling), which is the main
    // feed-scroll jank source.
    val segments = remember(content, mediaURLs, linkURLs) { cachedContentSegments(content, mediaURLs + linkURLs) }

    // Resolve mention display-names + build the styled string. This is cheap
    // (map lookups + string appends, no regex), so it can re-run when profiles
    // or theme change without hurting scroll.
    // Clean mode masks the words as shown (CleanMode); read here so a switch redraws.
    val clean = com.nostrvault.util.CleanMode.enabled
    val annotated = remember(segments, profiles, colors.primaryText, emojis, clean) {
        buildAnnotatedString {
            for (segment in segments) {
                when (segment) {
                    // Inline markdown, as the iPhone renders it.
                    is ContentSegment.PlainText -> appendTextWithEmoji(com.nostrvault.util.CleanMode.shown(segment.text), emojis)

                    is ContentSegment.Mention -> {
                        val displayName = profiles[segment.pubkey]?.bestName
                            ?: mentionFallbackLabel(segment)
                        pushStringAnnotation("profile", segment.pubkey)
                        withStyle(SpanStyle(color = colors.primaryText, fontWeight = FontWeight.Medium)) {
                            append("@$displayName")
                        }
                        pop()
                    }

                    is ContentSegment.Url -> {
                        pushStringAnnotation("url", segment.url)
                        withStyle(SpanStyle(color = colors.primaryText)) {
                            append(segment.displayUrl)
                        }
                        pop()
                    }

                    is ContentSegment.Hashtag -> {
                        pushStringAnnotation("hashtag", segment.tag)
                        withStyle(SpanStyle(color = colors.primaryText)) {
                            append(com.nostrvault.util.CleanMode.shown(segment.text))
                        }
                        pop()
                    }

                    // Quoted note references and media URLs are stripped from text
                    is ContentSegment.QuoteRef, is ContentSegment.MediaUrl -> {}
                }
            }
        }
    }

    if (annotated.text.isBlank()) return
    val emojiContent = remember(emojis) { customEmojiInlineContent(emojis) }

    if (selectable) {
        // The links are built once per string; they call through these so a
        // recomposed caller's new lambdas are the ones that run.
        val currentProfileClick by rememberUpdatedState(onProfileClick)
        val currentOpenHashtag by rememberUpdatedState(openHashtag)
        val linked = remember(annotated, openHashtag != null) {
            withContentLinks(annotated, hashtagsClickable = openHashtag != null) { tag, item ->
                when (tag) {
                    "profile" -> currentProfileClick(item)
                    "url" -> try { uriHandler.openUri(item) } catch (_: Exception) {}
                    "hashtag" -> currentOpenHashtag?.invoke(item)
                }
            }
        }
        SelectionContainer(modifier = modifier) {
            BasicText(
                text = linked,
                style = TextStyle(color = textColor, fontSize = fontSize, lineHeight = lineHeight),
                inlineContent = emojiContent,
            )
        }
        return
    }

    if (emojiContent.isNotEmpty()) {
        // ClickableText draws no inline content, so the same taps on a BasicText.
        TappableEmojiText(
            text = annotated,
            inlineContent = emojiContent,
            style = TextStyle(color = textColor, fontSize = fontSize, lineHeight = lineHeight),
            modifier = modifier,
        ) { offset ->
            annotated.getStringAnnotations("profile", offset, offset).firstOrNull()?.let {
                onProfileClick(it.item)
                return@TappableEmojiText
            }
            annotated.getStringAnnotations("url", offset, offset).firstOrNull()?.let {
                try { uriHandler.openUri(it.item) } catch (_: Exception) {}
                return@TappableEmojiText
            }
            if (openHashtag != null) {
                annotated.getStringAnnotations("hashtag", offset, offset).firstOrNull()?.let {
                    openHashtag(it.item)
                    return@TappableEmojiText
                }
            }
            onPlainTextClick?.invoke()
        }
        return
    }

    @Suppress("DEPRECATION")
    ClickableText(
        text = annotated,
        style = TextStyle(
            color = textColor,
            fontSize = fontSize,
            lineHeight = lineHeight,
        ),
        onClick = { offset ->
            annotated.getStringAnnotations("profile", offset, offset).firstOrNull()?.let {
                onProfileClick(it.item)
                return@ClickableText
            }
            annotated.getStringAnnotations("url", offset, offset).firstOrNull()?.let {
                try { uriHandler.openUri(it.item) } catch (_: Exception) {}
                return@ClickableText
            }
            if (openHashtag != null) {
                annotated.getStringAnnotations("hashtag", offset, offset).firstOrNull()?.let {
                    openHashtag(it.item)
                    return@ClickableText
                }
            }
            // No annotation matched — plain text was tapped; propagate to parent
            onPlainTextClick?.invoke()
        },
        modifier = modifier,
    )
}

/** [text] with its inline markdown applied and the markers dropped. See [InlineMarkdown]. */
internal fun AnnotatedString.Builder.appendInlineMarkdown(text: String) {
    for (run in InlineMarkdown.parse(text)) {
        if (!run.bold && !run.italic && !run.strike && !run.code) {
            append(run.text)
            continue
        }
        val style = SpanStyle(
            fontWeight = if (run.bold) FontWeight.Bold else null,
            fontStyle = if (run.italic) FontStyle.Italic else null,
            textDecoration = if (run.strike) TextDecoration.LineThrough else null,
            fontFamily = if (run.code) FontFamily.Monospace else null,
        )
        withStyle(style) { append(run.text) }
    }
}

/**
 * [annotated] with each profile / url / hashtag string annotation also made a
 * clickable link over the same range, calling [onLink] with the annotation's
 * tag and item. Text styling is left as it was built. Hashtags only become
 * links when [hashtagsClickable], matching the tap path, where a screen with no
 * hashtag feed leaves them inert.
 */
internal fun withContentLinks(
    annotated: AnnotatedString,
    hashtagsClickable: Boolean,
    onLink: (tag: String, item: String) -> Unit,
): AnnotatedString {
    val tags = if (hashtagsClickable) listOf("profile", "url", "hashtag") else listOf("profile", "url")
    return AnnotatedString.Builder(annotated).apply {
        for (range in annotated.getStringAnnotations(0, annotated.length)) {
            if (range.tag !in tags) continue
            addLink(
                LinkAnnotation.Clickable(range.tag) { onLink(range.tag, range.item) },
                range.start,
                range.end,
            )
        }
    }.toAnnotatedString()
}

// ── Content parsing ──────────────────────────────────────────────

internal sealed class ContentSegment {
    data class PlainText(val text: String) : ContentSegment()
    /** [identifier] is the bech32 as written (npub1…/nprofile1…), for the label before a profile loads. */
    data class Mention(val pubkey: String, val identifier: String = "") : ContentSegment()
    data class Url(val url: String, val displayUrl: String) : ContentSegment()
    /** [text] as written ("#Bitcoin"); [tag] is what its feed asks for ("bitcoin"). */
    data class Hashtag(val text: String, val tag: String) : ContentSegment()
    data class QuoteRef(val identifier: String) : ContentSegment()
    data class MediaUrl(val url: String) : ContentSegment()
}

private val NOSTR_MENTION_REGEX = NostrMentions.MENTION_REGEX
private val NOSTR_QUOTE_REGEX = NostrMentions.QUOTE_REGEX

private val URL_REGEX = Regex(
    """https?://[^\s<>")\]]*[^\s<>")\].,;:!?'"]""",
    RegexOption.IGNORE_CASE,
)

/**
 * A #hashtag: letters/digits/underscore after a # that starts a word, with at
 * least one letter, so URL fragments (`page#top`), HTML entities, markdown
 * labels and issue numbers ("#123") stay plain. Same pattern as iOS
 * `NostrContentFormatter.hashtagRegex`.
 */
private val HASHTAG_REGEX = Regex(
    """(?<![\p{L}\p{N}_/#&\]\[])#([\p{L}\p{N}_]*\p{L}[\p{L}\p{N}_]*)""",
)

// `remember` above dies when the row scrolls off; this outlives it, so a note
// coming back into view is not parsed again on the main thread.
private val segmentCache = ParseCache<Pair<String, Set<String>>, List<ContentSegment>>(500)

/** [parseContentSegments], parsed once per (text, stripped URLs) while in recent use. */
internal fun cachedContentSegments(content: String, strippedURLs: Set<String>): List<ContentSegment> =
    segmentCache.getOrPut(content to strippedURLs) { parseContentSegments(content, strippedURLs) }

/** [strippedURLs] are dropped from the text: media, and links drawn as cards. */
internal fun parseContentSegments(
    rawContent: String,
    strippedURLs: Set<String>,
): List<ContentSegment> {
    // `npub1…` written without `nostr:` gets the same mention (iOS #1250).
    val content = BareNostrRefs.prefixBarePeople(rawContent)
    // Collect all matches with their ranges
    data class Match(val range: IntRange, val segment: ContentSegment)

    val matches = mutableListOf<Match>()
    // Characters already inside a match. A per-match `matches.any { overlaps }`
    // was quadratic: a note of 20k hashtags hung the main thread (crash review A3).
    val taken = BooleanArray(content.length)
    fun overlaps(r: IntRange): Boolean {
        for (i in r) if (taken[i]) return true
        return false
    }
    fun add(match: Match) {
        for (i in match.range) taken[i] = true
        matches.add(match)
    }

    // nostr: mentions (npub, nprofile). Display-name resolution is deferred to
    // render time so this parse stays content-only (and memoizable).
    for (m in NOSTR_MENTION_REGEX.findAllOnce(content)) {
        val identifier = m.groupValues[1]
        val pubkey = NostrMentions.resolvePubkey(identifier)
        if (pubkey != null) {
            add(Match(m.range, ContentSegment.Mention(pubkey, identifier)))
        }
    }

    // nostr: quote references (note, nevent, naddr) — stripped from display
    for (m in NOSTR_QUOTE_REGEX.findAllOnce(content)) {
        // A group's naddr (kind 39000) is a link to the group, not a quote (GroupPostLinks).
        val group = com.nostrvault.data.model.groups.GroupPostLinks.invite("nostr:" + m.groupValues[1])
        if (group != null) {
            add(Match(m.range, ContentSegment.Url("nostr:" + m.groupValues[1], com.nostrvault.data.model.groups.GroupPostLinks.label(group))))
            continue
        }
        add(Match(m.range, ContentSegment.QuoteRef(m.groupValues[1])))
    }

    // The same codes without `nostr:`: a short link where they stand, nothing fetched.
    for (post in BareNostrRefs.posts(content)) add(Match(post.range, ContentSegment.Url(post.link, post.label)))

    // A group's app link (`nostrvault://group?ref=…`) taps like a web link.
    for (m in com.nostrvault.data.model.groups.GroupPostLinks.APP_LINK.findAllOnce(content)) {
        val group = com.nostrvault.data.model.groups.GroupPostLinks.invite(m.value) ?: continue
        add(Match(m.range, ContentSegment.Url(m.value, com.nostrvault.data.model.groups.GroupPostLinks.label(group))))
    }

    // URLs — split into media (stripped) vs regular (clickable)
    for (m in URL_REGEX.findAllOnce(content)) {
        val url = m.value
        // Skip if this range overlaps a nostr: mention/quote already captured
        if (overlaps(m.range)) continue

        if (url in strippedURLs) {
            add(Match(m.range, ContentSegment.MediaUrl(url)))
        } else {
            val group = com.nostrvault.data.model.groups.GroupPostLinks.invite(url)
            add(Match(m.range, ContentSegment.Url(url, group?.let { com.nostrvault.data.model.groups.GroupPostLinks.label(it) } ?: linkDisplayLabel(url))))
        }
    }

    // BUD-10 `blossom:` links drawn as media are dropped too; others stay text.
    for (m in com.nostrvault.data.model.BlossomUri.TOKEN.findAllOnce(content)) {
        if (m.value !in strippedURLs) continue
        if (overlaps(m.range)) continue
        add(Match(m.range, ContentSegment.MediaUrl(m.value)))
    }

    // htree:// photos drawn as media are dropped too; others stay text.
    for (m in com.nostrvault.data.model.HtreeLink.TOKEN.findAllOnce(content)) {
        if (m.value !in strippedURLs) continue
        if (overlaps(m.range)) continue
        add(Match(m.range, ContentSegment.MediaUrl(m.value)))
    }

    // Hashtags
    for (m in HASHTAG_REGEX.findAllOnce(content)) {
        if (overlaps(m.range)) continue
        add(Match(m.range, ContentSegment.Hashtag(m.value, m.groupValues[1].lowercase())))
    }

    // Sort by position and build segment list
    matches.sortBy { it.range.first }

    val segments = mutableListOf<ContentSegment>()
    var cursor = 0

    for (match in matches) {
        if (match.range.first > cursor) {
            segments.add(ContentSegment.PlainText(content.substring(cursor, match.range.first)))
        }
        segments.add(match.segment)
        cursor = match.range.last + 1
    }

    if (cursor < content.length) {
        segments.add(ContentSegment.PlainText(content.substring(cursor)))
    }

    return closeGaps(segments)
}

/**
 * Close the holes that stripped URLs and quote references leave behind, the
 * way iOS `stripURLs` does: "see https://x.com now" reads "see now", not
 * "see  now", and nothing hangs at either end. Text either side of a stripped
 * piece is joined first, so the gap that spans it collapses too.
 */
private fun closeGaps(segments: List<ContentSegment>): List<ContentSegment> {
    val joined = mutableListOf<ContentSegment>()
    for (segment in segments) {
        when (segment) {
            is ContentSegment.QuoteRef, is ContentSegment.MediaUrl -> {}
            is ContentSegment.PlainText -> {
                val last = joined.lastOrNull()
                if (last is ContentSegment.PlainText) {
                    joined[joined.lastIndex] = ContentSegment.PlainText(last.text + segment.text)
                } else {
                    joined.add(segment)
                }
            }
            else -> joined.add(segment)
        }
    }
    val tidied = joined.map {
        if (it is ContentSegment.PlainText) ContentSegment.PlainText(NostrMentions.collapseGaps(it.text)) else it
    }.toMutableList()
    (tidied.firstOrNull() as? ContentSegment.PlainText)?.let { tidied[0] = ContentSegment.PlainText(it.text.trimStart()) }
    (tidied.lastOrNull() as? ContentSegment.PlainText)?.let { tidied[tidied.lastIndex] = ContentSegment.PlainText(it.text.trimEnd()) }
    return tidied.filterNot { it is ContentSegment.PlainText && it.text.isEmpty() }
}

/**
 * A link's label in the text (iOS NostrContentFormatter): the domain without
 * `www.`, plus the path cut at 20 characters; the URL itself if it won't parse.
 */
internal fun linkDisplayLabel(url: String): String {
    val uri = runCatching { java.net.URI(url) }.getOrNull()
    val host = uri?.host ?: return url
    val domain = host.removePrefix("www.")
    // Foundation's URL.path drops a trailing slash; java.net.URI keeps it.
    val path = uri.path.orEmpty().let { if (it.length > 1) it.trimEnd('/') else it }
    if (path.length <= 1) return domain
    return domain + if (path.length > 20) path.take(20) + "..." else path
}

/** iOS: "@" is added by the caller; the bech32's first 12 characters and "..." until the profile loads. */
internal fun mentionFallbackLabel(segment: ContentSegment.Mention): String =
    if (segment.identifier.isNotEmpty()) segment.identifier.take(12) + "..."
    else segment.pubkey.take(8) + "..."

/**
 * A huge note's first part for a feed row: the text is parsed on the main
 * thread and drawn with no length cap, so a 64 KB note (or one with thousands
 * of hashtags or links) stalled every scroll past it (crash review A3/A4).
 * Same rule as iOS `HugeNoteClamp` (#3847); the opened note shows it whole.
 */
object HugeNoteClamp {
    const val MAX_CHARACTERS = 3_000

    data class Clamped(val text: String, val clamped: Boolean)

    /** [text] cut at the last whitespace before [limit] (with "…"), and whether it was cut. */
    fun clamp(text: String, limit: Int = MAX_CHARACTERS): Clamped {
        if (text.length <= limit) return Clamped(text, false)
        // Never split a surrogate pair at the cut.
        var end = limit
        if (Character.isHighSurrogate(text[end - 1])) end -= 1
        var cut = text.substring(0, end)
        // Never split a word or a URL; a single 3,000-character word is cut as is.
        val space = cut.indexOfLast { it.isWhitespace() }
        if (space > limit / 2) cut = cut.substring(0, space)
        return Clamped(cut + "…", true)
    }
}
