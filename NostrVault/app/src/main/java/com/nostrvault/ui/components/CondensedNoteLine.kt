package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.data.model.NIP88Poll
import com.nostrvault.data.model.VaultNoteScope
import com.nostrvault.data.model.condensedTitle
import com.nostrvault.ui.theme.*

/**
 * Engagement counts shown beneath a condensed line. Zero fields simply don't
 * draw, so a caller that has no data can pass [CondensedEngagement.NONE].
 * Mirrors iOS `CondensedEngagement`.
 */
data class CondensedEngagement(
    val reactions: Int = 0,
    val reposts: Int = 0,
    val zaps: Int = 0,
    val topEmoji: String? = null,
) {
    val isEmpty: Boolean get() = reactions == 0 && reposts == 0 && zaps == 0

    companion object {
        val NONE = CondensedEngagement()
    }
}

/**
 * The glyph that says a condensed line is not a plain note. The same symbols
 * as the feed picker and the Vault. iOS: `CondensedNoteLine.kindMarker`.
 */
enum class CondensedKindMarker(val label: String) {
    ARTICLE("Article"),
    RECIPE("Recipe"),
    HIGHLIGHT("Highlight"),
    POLL("Poll");

    val icon: ImageVector
        get() = when (this) {
            ARTICLE -> NostrVaultIcons.Articles
            RECIPE -> NostrVaultIcons.Recipes
            HIGHLIGHT -> NostrVaultIcons.Highlights
            POLL -> NostrVaultIcons.Polls
        }

    fun tint(themeColor: Color): Color = when (this) {
        ARTICLE -> themeColor
        RECIPE -> ZapOrange
        HIGHLIGHT -> WarningYellow
        POLL -> PollTeal
    }

    companion object {
        /**
         * Reads only the note the line shows. A resolved repost carries its
         * original's kind and tags, so a reposted article is marked; a quote
         * of one is a kind 1 and is not.
         */
        fun of(note: FeedNote): CondensedKindMarker? = when (note.displayKind) {
            VaultNoteScope.ARTICLE_KIND -> if (VaultNoteScope.isRecipe(note.tags)) RECIPE else ARTICLE
            VaultNoteScope.HIGHLIGHT_KIND -> HIGHLIGHT
            NIP88Poll.KIND -> POLL
            else -> null
        }
    }
}

/** iOS `.teal` in dark mode. */
private val PollTeal = Color(0xFF40C8E0)

/** One source for the indent so a line and the row that replaces it when tapped share a left edge. */
fun condensedIndentWidth(depth: Int): Dp =
    (minOf(depth, FeedThreadGrouping.MAX_DEPTH) * 14).dp

/**
 * The rail that ties a reply back to what it answers: a line down the left edge,
 * as tall as the row, with the content set in past it. Mirrors iOS
 * `CondensedNoteLine.rail` (1.5 wide, 8 of space after).
 *
 * Drawn behind rather than as a child Box: a `fillMaxHeight` child of a row in a
 * lazy list gets no height to fill, and padding inside its 1.5 dp width left it
 * nothing to paint, so the line never showed on Android.
 */
fun Modifier.threadRail(color: Color, isOled: Boolean): Modifier =
    drawBehind {
        drawRect(
            color = color.copy(alpha = if (isOled) 0.35f else 0.22f),
            size = Size(THREAD_RAIL_WIDTH.toPx(), size.height),
        )
    }.padding(start = THREAD_RAIL_WIDTH + 8.dp)

private val THREAD_RAIL_WIDTH = 1.5.dp

/**
 * The single condensed representation of a note.
 *
 * The feed's condensed and threaded layouts both draw through here, and so
 * does the thread view's condensed mode, so the surfaces cannot disagree about
 * how dense "condensed" is. In the thread view only the conversation around
 * the note goes condensed: the note you are reading stays full size with its
 * action bar, so a reply is one tap from wherever you landed. Mirrors iOS
 * `CondensedNoteLine.swift`.
 */
@Composable
fun CondensedNoteLine(
    note: FeedNote,
    profile: FeedProfile?,
    profiles: Map<String, FeedProfile> = emptyMap(),
    /** The author to credit when it isn't `note.pubkey` — a bare kind-6 repost shows the original author. */
    displayPubkey: String? = null,
    /** 0 is a root or standalone note; each step indents under a thread rail. */
    depth: Int = 0,
    /** Draws the purple selection treatment — the focused note in a thread card. */
    isFocused: Boolean = false,
    /** Replies in this thread directly under this note. */
    replyCount: Int = 0,
    /** Text to show instead of `note.content` — an article's title, or the original note behind an empty repost. */
    contentOverride: String? = null,
    mediaURLs: List<String> = emptyList(),
    engagement: CondensedEngagement = CondensedEngagement.NONE,
    showsMediaThumbnail: Boolean = true,
    /** A Translate button under the text for posts in another language. */
    showsTranslate: Boolean = false,
    onProfileClick: (String) -> Unit = {},
    /** The avatar opens this quick menu, as a full note's does; without it, the profile. */
    avatarMenu: AvatarMenuActions? = null,
    /** The menu's Web of Trust item, where the screen offers it. */
    onTrustWeb: ((String) -> Unit)? = null,
    onTap: (() -> Unit)? = null,
    /**
     * Notes this one quotes, drawn under it as the expanded feed draws them.
     * Resolved by the caller ([CondensedQuote.resolve]) so a quote that lands
     * later redraws the line. Nothing draws without [quoteActions].
     */
    quotes: List<CondensedQuote> = emptyList(),
    quoteActions: CondensedQuoteActions? = null,
    themeColor: Color = LocalNostrVaultColors.current.primary,
    modifier: Modifier = Modifier,
) {
    val isOled = LocalOledMode.current
    val isRoot = depth == 0
    val authorPubkey = displayPubkey ?: note.pubkey
    val displayName = profile?.bestName ?: shortKey(authorPubkey)
    // An article's lines go on its title, a poll's on its question (iOS condensedTitle).
    // A huge note is parsed for its first part only: the line shows at most
    // 12 lines, and the whole text parsed on the main thread stalled the
    // scroll (crash review A4, iOS HugeNoteClamp #3847). Opened, it is whole.
    val fullContent = contentOverride ?: note.condensedTitle ?: note.content
    val displayContent = remember(fullContent) { HugeNoteClamp.clamp(fullContent).text }

    val avatarSize = if (isRoot) 32.dp else 26.dp
    val nameSize = if (isRoot) 13.sp else 12.sp
    val bodySize = if (isRoot) 14.sp else 13.sp
    // From Settings (Threaded View): replies show one fewer line than the root.
    val bodyLineLimit = LocalFeedLineLimits.current.threadedLines(isRoot)

    // A line lives inside a thread card, which draws the chrome; only the
    // focused line gets its own tint and outline.
    val backgroundColor =
        if (isFocused) themeColor.copy(alpha = if (isOled) 0.10f else 0.12f) else Color.Transparent
    val borderColor =
        if (isFocused) themeColor.copy(alpha = if (isOled) 0.6f else 0.4f) else Color.Transparent
    val borderWidth = if (isFocused) 1.5.dp else 0.dp
    val cornerRadius = 8.dp

    Row(
        modifier = modifier
            .padding(start = condensedIndentWidth(depth))
            .then(if (onTap != null) Modifier.clickable(onClick = onTap) else Modifier)
            .then(if (depth > 0) Modifier.threadRail(themeColor, isOled) else Modifier),
        verticalAlignment = Alignment.Top,
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .background(backgroundColor, RoundedCornerShape(cornerRadius))
                .border(borderWidth, borderColor, RoundedCornerShape(cornerRadius))
                .padding(horizontal = 8.dp, vertical = 6.dp),
        ) {
            Row(verticalAlignment = Alignment.Top) {
                AvatarWithMenu(
                    pubkey = authorPubkey,
                    displayName = displayName,
                    menu = avatarMenu,
                    onProfileClick = onProfileClick,
                    onTrustWeb = onTrustWeb,
                ) { avatarModifier ->
                    AvatarImage(
                        url = profile?.pictureURL,
                        pubkey = authorPubkey,
                        size = avatarSize,
                        displayName = profile?.bestName,
                        modifier = avatarModifier.linePart(LinePart.AVATAR),
                    )
                }

                Spacer(Modifier.width(8.dp))

                Column(modifier = Modifier.weight(1f)) {
                    // Header: name · time · reply / repost / quote / kind markers
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            text = displayName,
                            color = PrimaryText,
                            fontWeight = FontWeight.SemiBold,
                            fontSize = nameSize,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            // The name opens the profile, as on a full post; the
                            // photo opens the quick menu (iOS CondensedNoteLine).
                            modifier = Modifier
                                .weight(1f, fill = false)
                                .linePart(LinePart.NAME, nameSize.value)
                                .clickable { onProfileClick(authorPubkey) },
                        )
                        if (!profile?.nip05.isNullOrBlank()) {
                            Spacer(Modifier.width(3.dp))
                            Icon(
                                imageVector = NostrVaultIcons.Verified,
                                contentDescription = "Verified",
                                tint = Color(0xFF33CC99),
                                modifier = Modifier.size(9.dp),
                            )
                        }
                        if (note.isFromNostrVault) {
                            NostrVaultBadge(size = 9.dp, leadingGap = 3.dp)
                        }
                        Text(
                            text = " · ${formatTimestamp(note.postedAt.time / 1000)}",
                            color = TertiaryText,
                            fontSize = 11.sp,
                            maxLines = 1,
                        )
                        Spacer(Modifier.weight(1f))
                        if (note.showsReplyMarker && depth == 0) {
                            // A reply marker is noise inside a thread — the rail already says it.
                            Icon(
                                imageVector = NostrVaultIcons.Reply,
                                contentDescription = null,
                                tint = themeColor.copy(alpha = 0.7f),
                                modifier = Modifier.size(10.dp),
                            )
                        }
                        if (note.repostedBy != null) {
                            Spacer(Modifier.width(4.dp))
                            Icon(
                                imageVector = NostrVaultIcons.Repost,
                                contentDescription = null,
                                tint = RepostGreen.copy(alpha = 0.7f),
                                modifier = Modifier.size(10.dp),
                            )
                        }
                        // Same glyph as the full card's Quote button. iOS: CondensedNoteLine.
                        if (note.quotedEventIds.isNotEmpty()) {
                            Spacer(Modifier.width(4.dp))
                            Icon(
                                imageVector = NostrVaultIcons.Quote,
                                contentDescription = "Quote",
                                tint = InfoBlue.copy(alpha = 0.7f),
                                modifier = Modifier.size(10.dp),
                            )
                        }
                        CondensedKindMarker.of(note)?.let { marker ->
                            Spacer(Modifier.width(4.dp))
                            Icon(
                                imageVector = marker.icon,
                                contentDescription = marker.label,
                                tint = marker.tint(themeColor).copy(alpha = 0.7f),
                                modifier = Modifier.size(10.dp),
                            )
                        }
                    }

                    // Every URL comes out of the line (#170 parity); links come
                    // from the text actually shown, which an override replaces.
                    val (bodyMedia, bodyLinks) = remember(displayContent, mediaURLs, note.mediaURLs) {
                        val media = FeedNote.parseMediaURLs(displayContent).toSet() + mediaURLs + note.mediaURLs
                        media to FeedNote.parseLinkURLs(displayContent, media)
                    }
                    // A group link leaves the line too, for its own chip (CondensedGroupChip).
                    val groupLinks = remember(displayContent) { com.nostrvault.data.model.groups.GroupPostLinks.inText(displayContent) }
                    val (plainText, mentions) = remember(note.id, displayContent, profiles, bodyMedia, bodyLinks, groupLinks) {
                        val (text, mentions) = NostrMentions.toPlainTextWithMentions(
                            displayContent, profiles, bodyMedia, bodyLinks.toSet() + groupLinks.map { it.first })
                        NostrMentions.squeezeBlankLines(NostrMentions.collapseGaps(text)).trim() to mentions
                    }
                    // A mention opens its profile; a tap off it still opens the line.
                    val openProfile by rememberUpdatedState(onProfileClick)
                    val linkedText = remember(plainText, mentions, themeColor) {
                        CondensedBodyLinks.build(plainText, mentions, themeColor) { openProfile(it) }
                    }
                    if (plainText.isNotBlank()) {
                        Spacer(Modifier.height(2.dp))
                        val line = @Composable {
                            // iOS: full white on the root line, 85% (80% OLED) on
                            // replies; newlines stay inside the line limit.
                            Text(
                                text = linkedText,
                                color = PrimaryText.copy(alpha = if (isRoot) 1f else if (isOled) 0.8f else 0.85f),
                                fontSize = bodySize,
                                maxLines = bodyLineLimit,
                                overflow = TextOverflow.Ellipsis,
                                lineHeight = (bodySize.value + 4).sp,
                                modifier = Modifier.linePart(LinePart.TEXT, bodySize.value),
                            )
                        }
                        if (showsTranslate) {
                            TranslatableNoteText(
                                // The note's own text (a poll's whole body, not its
                                // one-line summary), so the translation cached under
                                // this key is the one the full card shows too.
                                noteKey = note.effectiveEventId,
                                content = contentOverride ?: note.content,
                                profiles = profiles,
                                mediaURLs = bodyMedia,
                                linkURLs = bodyLinks.toSet(),
                                fontSize = bodySize,
                                lineHeight = (bodySize.value + 4).sp,
                                maxLines = bodyLineLimit,
                                original = line,
                            )
                        } else {
                            line()
                        }
                    }

                    if (bodyLinks.isNotEmpty()) {
                        Spacer(Modifier.height(3.dp))
                        CondensedLinkChip(bodyLinks, themeColor)
                    }
                    groupLinks.firstOrNull()?.let { (link, invite) ->
                        Spacer(Modifier.height(3.dp))
                        CondensedGroupChip(link, invite, themeColor)
                    }

                    if (!engagement.isEmpty) {
                        Spacer(Modifier.height(2.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            if (engagement.reactions > 0) {
                                EngagementChip(text = engagement.topEmoji ?: "❤️", count = engagement.reactions)
                            }
                            if (engagement.zaps > 0) {
                                EngagementChip(icon = NostrVaultIcons.Zap, tint = ZapOrange, count = engagement.zaps)
                            }
                            if (engagement.reposts > 0) {
                                EngagementChip(icon = NostrVaultIcons.Repost, tint = RepostGreen, count = engagement.reposts)
                            }
                        }
                    }
                }

                if (showsMediaThumbnail && mediaURLs.isNotEmpty()) {
                    Spacer(Modifier.width(8.dp))
                    CondensedMediaThumbnail(
                        mediaURLs, size = if (isRoot) 80.dp else 56.dp, tags = note.tags,
                        slot = LocalLineSide.current?.slot, modifier = Modifier.linePart(LinePart.MEDIA),
                    )
                }
            }
            // Under the text, lined up with it; below the thumbnail rather than
            // beside it, so a quote keeps the line's width. iOS: quotedNotes.
            if (quotes.isNotEmpty() && quoteActions != null) {
                Spacer(Modifier.height(6.dp))
                CondensedQuotedNotes(
                    quotes = quotes,
                    profiles = profiles,
                    actions = quoteActions,
                    modifier = Modifier.padding(start = avatarSize + 8.dp),
                )
            }
        }
    }
}

/** The first link's domain, `+N` for the rest: links the line no longer prints. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun CondensedLinkChip(links: List<String>, tint: Color) {
    val label = if (links.size == 1) "Link to ${linkDomain(links[0])}" else "${links.size} links"
    val uriHandler = LocalUriHandler.current
    var showingAll by remember { mutableStateOf(false) }
    val open = { url: String -> try { uriHandler.openUri(url) } catch (_: Exception) {} }
    // A tap opens the first link without opening the line; a long press
    // lists them all when there are several (iOS CondensedLinkChip).
    Box {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp),
            modifier = Modifier
                .combinedClickable(
                    onClick = { open(links[0]) },
                    onLongClick = if (links.size > 1) ({ showingAll = true }) else null,
                    onClickLabel = "Open link",
                )
                .semantics(mergeDescendants = true) { contentDescription = label },
        ) {
            Icon(
                imageVector = NostrVaultIcons.LinkIcon,
                contentDescription = null,
                tint = tint.copy(alpha = 0.8f),
                modifier = Modifier.size(10.dp),
            )
            Text(
                text = linkDomain(links[0]) + if (links.size > 1) " +${links.size - 1}" else "",
                color = tint.copy(alpha = 0.9f),
                fontSize = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        DropdownMenu(expanded = showingAll, onDismissRequest = { showingAll = false }) {
            links.forEach { url ->
                DropdownMenuItem(
                    text = { Text(url.removePrefix("https://").removePrefix("http://"), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    onClick = { showingAll = false; open(url) },
                )
            }
        }
    }
}

@Composable
private fun EngagementChip(
    count: Int,
    text: String? = null,
    icon: androidx.compose.ui.graphics.vector.ImageVector? = null,
    tint: Color = SecondaryText,
) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        when {
            icon != null -> Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(8.dp))
            text != null -> Text(text, fontSize = 9.sp)
        }
        Text("$count", color = SecondaryText, fontSize = 9.sp, fontWeight = FontWeight.SemiBold)
    }
}

/**
 * The photo at the right of a condensed line, whole and at its own shape inside
 * a `size` square (no crop: Logen 11-01), with a +N badge when the note carries
 * more than one. A quoted note on a condensed line uses the same thumbnail, so
 * a quote's photo gets no bigger treatment than the note's own. iOS:
 * CondensedMediaThumbnail.
 */
@Composable
internal fun CondensedMediaThumbnail(
    mediaURLs: List<String>,
    size: Dp = 56.dp,
    tags: List<List<String>> = emptyList(),
    /** The feed line it is in, which can open into the full photo; null elsewhere. */
    slot: LineSlot? = null,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val url = mediaURLs.first()
    // A thumbnail is a grid tile: the host's small copy when there is one; in Low data a big photo waits for a tap.
    val video = remember(url) { isVideoUrl(url) }
    val photo = rememberPhotoLoad(url, tags, com.nostrvault.data.model.MediaPolicy.PhotoPurpose.GRID)
    var overCap by remember(url) { mutableStateOf(false) }
    // The photo's width / height once it loads; a square until then.
    var ratio by remember(url) { mutableStateOf<Float?>(null) }
    val shape = RoundedCornerShape(6.dp)
    // The square keeps the text column the same width on every line; the
    // picture sits in its top right corner.
    Box(modifier.size(size), contentAlignment = Alignment.TopEnd) {
        Box(Modifier.thumbnailShape(size, ratio)) {
            if (!video && (photo.isTap || overCap)) {
                TapToLoadPhoto(url, photo.sizeLabel, Modifier.fillMaxSize().clip(shape), compact = true)
            } else AsyncImage(
                model = ImageRequest.Builder(context)
                    .data(remember(url, tags, photo) { if (video) threadThumbModel(tags, url) else photo.model ?: url })
                    .withReadCap(if (video) 0 else photo.readCap)
                    .size(if (size > 56.dp) 160 else 112)
                    .crossfade(false)
                    .build(),
                contentDescription = null,
                contentScale = ContentScale.Fit,
                onError = { if (it.result.throwable.isOverReadCap()) overCap = true },
                onSuccess = { state ->
                    val d = state.result.drawable
                    if (d.intrinsicWidth > 0 && d.intrinsicHeight > 0) {
                        ratio = d.intrinsicWidth.toFloat() / d.intrinsicHeight
                        if (slot != null) {
                            state.result.memoryCacheKey?.let { slot.thumbnail = url to it }
                            rememberThumbnailShape(url, shown = state.result.request.data, d.intrinsicWidth, d.intrinsicHeight)
                        }
                    }
                },
                modifier = Modifier
                    .fillMaxSize()
                    .clip(shape)
                    .background(if (ratio == null) TertiaryGroupedBg else Color.Transparent),
            )
            if (mediaURLs.size > 1) {
                Text(
                    text = "+${mediaURLs.size - 1}",
                    color = Color.White,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(4.dp)
                        .background(Color.Black.copy(alpha = 0.7f), RoundedCornerShape(50))
                        .padding(horizontal = 6.dp, vertical = 3.dp),
                )
            }
        }
    }
}

/**
 * Keeps a photo's shape from its thumbnail, so the post it opens into is laid
 * out at its final height even when its author gave no size. Only from the
 * photo itself ([shown] is [url]): a host's small copy or a video's poster may
 * be cut to another shape.
 */
internal fun rememberThumbnailShape(url: String, shown: Any?, width: Int, height: Int) {
    if (shown != url || isVideoUrl(url) || width <= 0 || height <= 0) return
    MediaAspectCache.put(url, width.toFloat() / height)
}

/** The fitted box for a photo of [ratio] (width / height) in a [side] square. */
private fun Modifier.thumbnailShape(side: Dp, ratio: Float?): Modifier = when {
    ratio == null -> this.size(side)
    ratio >= 1f -> this.size(width = side, height = side / ratio)
    else -> this.size(width = side * ratio, height = side)
}

/** iOS FeedNoteRow.shortKey: "npub…" and the key's last six characters. */
internal fun shortKey(key: String): String =
    if (key.length < 12) key else "npub…" + key.takeLast(6)

/** Sent from Nostr Vault on any platform: the `client` tag every Nostr Vault note carries. */
val FeedNote.isFromNostrVault: Boolean
    get() = tags.any { it.size > 1 && it[0] == "client" && it[1].startsWith("Nostr Vault") }

/**
 * Appearance → "Hide Nostr Vault logo on posts"
 * ([com.nostrvault.relay.HavenConfig.hideNostrVaultBadge]). Provided once in
 * MainActivity; false (logo shows) until the user turns it on.
 */
val LocalHideNostrVaultBadge = androidx.compose.runtime.compositionLocalOf { false }

/**
 * A tiny vault doorway, the app icon's shape, beside the author's name on
 * posts sent from Nostr Vault. Drawn rather than the icon image: the icon is
 * dark and turns into a blob at name size. iOS: NostrVaultBadge.
 * [leadingGap] is the space before it, so hiding it (LocalHideNostrVaultBadge)
 * leaves no gap after the name.
 */
@Composable
fun NostrVaultBadge(size: androidx.compose.ui.unit.Dp = 11.dp, leadingGap: androidx.compose.ui.unit.Dp = 0.dp) {
    if (LocalHideNostrVaultBadge.current) return
    if (leadingGap > 0.dp) Spacer(Modifier.width(leadingGap))
    // Always Nostr Vault's own orange (this mode's ramp), never the picked accent.
    val colors = AccentPalette.ramp(AppTheme.DEFAULT.key, AppPalette.light).scheme
    val color = colors.primary
    androidx.compose.foundation.Canvas(
        Modifier.size(width = size * 0.78f, height = size)
            .semantics { contentDescription = "Sent from Nostr Vault" },
    ) {
        val h = this.size.height
        val stroke = maxOf(1.dp.toPx(), h * 0.12f)
        val inset = stroke / 2
        val w = this.size.width - stroke
        val r = w / 2
        val center = androidx.compose.ui.geometry.Offset(this.size.width / 2, h / 2)
        // Soft glow behind it (iOS: two shadows). Canvas doesn't clip, so it spills past the box.
        drawCircle(
            androidx.compose.ui.graphics.Brush.radialGradient(
                listOf(color.copy(alpha = 0.45f), color.copy(alpha = 0f)), center = center, radius = h * 0.95f,
            ),
            radius = h * 0.95f, center = center,
        )
        val path = androidx.compose.ui.graphics.Path().apply {
            moveTo(inset, h - inset)
            lineTo(inset, inset + r)
            arcTo(androidx.compose.ui.geometry.Rect(inset, inset, inset + w, inset + w), 180f, 180f, false)
            lineTo(inset + w, h - inset)
            close()
        }
        // Lit from the keyhole, like the icon's doorway.
        val keyhole = androidx.compose.ui.geometry.Offset(this.size.width / 2, h * 0.67f)
        drawPath(path, androidx.compose.ui.graphics.Brush.radialGradient(
            listOf(color.copy(alpha = 0.55f), color.copy(alpha = 0f)), center = keyhole, radius = h * 0.6f,
        ))
        // Lighter along the top edge for a little depth.
        drawPath(path, androidx.compose.ui.graphics.Brush.verticalGradient(listOf(colors.primaryLight, color)),
            style = androidx.compose.ui.graphics.drawscope.Stroke(width = stroke))
        drawCircle(color.copy(alpha = 0.5f), radius = h * 0.2f, center = keyhole)
        drawCircle(colors.primaryLight, radius = h * 0.13f, center = keyhole)
    }
}
