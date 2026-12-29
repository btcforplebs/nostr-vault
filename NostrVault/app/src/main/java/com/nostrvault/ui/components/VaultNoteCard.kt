package com.nostrvault.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.TextButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventTimeoutCancellationException
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.ReactionDetail
import com.nostrvault.data.model.RepostDetail
import com.nostrvault.ui.theme.*
import java.util.Date

/**
 * Vault-style note card matching iOS VaultNoteRow exactly.
 * One layout: the expanded row with its inline engagement bar.
 * No parent notes, no quick-action buttons.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun VaultNoteCard(
    note: FeedNote,
    profile: FeedProfile?,
    profiles: Map<String, FeedProfile> = emptyMap(),
    /** Quoted events keyed by the lookup key `note.quotedEventIds` holds. */
    quotedNotes: Map<String, FeedNote> = emptyMap(),
    reactors: List<Pair<String, String>> = emptyList(),
    latestReactionDate: Date? = null,
    reposterPubkeys: List<String> = emptyList(),
    quoterPubkeys: List<String> = emptyList(),
    zappers: List<Pair<String, Long>> = emptyList(),
    noteType: VaultNoteType = VaultNoteType.TAGGED,
    onNoteClick: (String) -> Unit,
    /** Where a quoted long-form post opens; the note screen shows Markdown source. */
    onArticleClick: ((String) -> Unit)? = null,
    onProfileClick: (String) -> Unit,
    /** Null opens the card's own Reactions / Reposts / Quoted By sheet (iOS NoteRow owns these). */
    onReactorsClick: (() -> Unit)? = null,
    onRepostersClick: (() -> Unit)? = null,
    onQuotersClick: (() -> Unit)? = null,
    /**
     * Long-press menu on someone else's note (iOS NoteRow's context menu).
     * Report sends a NIP-56 report with the picked reason; the caller also
     * blocks the author, as everywhere else in the app.
     */
    onReport: ((reason: String, description: String) -> Unit)? = null,
    onBlock: (() -> Unit)? = null,
    /** First in the long-press menu: the Bookmarks page's bookmark items ([rememberBookmarkActions]). */
    bookmarkActions: List<NoteAction> = emptyList(),
    modifier: Modifier = Modifier,
) {
    var showReactors by remember { mutableStateOf(false) }
    var showReposters by remember { mutableStateOf(false) }
    var showQuoters by remember { mutableStateOf(false) }
    var showMenu by remember { mutableStateOf(false) }
    var showReport by remember { mutableStateOf(false) }
    var showBlockConfirm by remember { mutableStateOf(false) }
    val menuActions = buildList {
        addAll(bookmarkActions)
        if (noteType != VaultNoteType.MINE) {
            if (onReport != null) {
                add(NoteAction(NostrVaultIcons.Alert, "Report Post", destructive = true) { showReport = true })
            }
            if (onBlock != null) {
                add(NoteAction(NostrVaultIcons.Blocked, "Block User", destructive = true) { showBlockConfirm = true })
            }
        }
    }
    val colors = LocalNostrVaultColors.current
    // Zaps Only mode strips reactions from the inline engagement bar entirely.
    val effectiveReactors = if (LocalZapsOnlyMode.current) emptyList() else reactors

    // Relay-tab cards had no border at all — only a background — while feed
    // cards carried the accent outline, so posts looked different depending on
    // which tab you were on. Matches NoteCard's treatment, including its OLED
    // bump (the outline has to work harder against true black).
    val isOled = LocalOledMode.current
    val cardShape = RoundedCornerShape(12.dp)
    Box(
        modifier = modifier
            .fillMaxWidth()
            .then(if (isUncarded) Modifier else Modifier
                .clip(cardShape)
                .background(SecondaryGroupedBg)
                .border(
                    BorderStroke(
                        if (isOled) 1.dp else 0.8.dp,
                        colors.primary.copy(alpha = if (isOled) 0.18f else 0.12f),
                    ),
                    cardShape,
                ))
            // The post's text takes its own presses: without this a long press there opens the post.
            .then(if (bookmarkActions.isEmpty()) Modifier else Modifier.longPressAnywhere { showMenu = true })
            .combinedClickable(
                onClick = { onNoteClick(note.id) },
                onLongClick = if (menuActions.isNotEmpty()) ({ showMenu = true }) else null,
            ),
    ) {
        NoteActionsMenu(
            expanded = showMenu,
            actions = menuActions,
            onDismiss = { showMenu = false },
        )
        ExpandedLayout(
            note = note,
            quotedNotes = quotedNotes,
            profile = profile,
            profiles = profiles,
            onArticleClick = onArticleClick,
            onNoteClick = onNoteClick,
            reactors = effectiveReactors,
            latestReactionDate = latestReactionDate,
            reposterPubkeys = reposterPubkeys,
            quoterPubkeys = quoterPubkeys,
            zappers = zappers,
            noteType = noteType,
            onProfileClick = onProfileClick,
            onReactorsClick = onReactorsClick ?: { showReactors = true },
            onRepostersClick = onRepostersClick ?: { showReposters = true },
            onQuotersClick = onQuotersClick ?: { showQuoters = true },
        )
    }

    // The engagement bar's counts open who reacted / reposted / quoted, as on
    // iOS (VaultNoteRow's ReactorsListView, RepostersListView, QuotersListView).
    // Tapping a person closes the sheet and opens their profile.
    if (showReactors) {
        ReactorsSheet(
            reactions = effectiveReactors.distinctBy { it.first }
                .map { (pubkey, emoji) -> ReactionDetail(id = pubkey, pubkey = pubkey, emoji = emoji) },
            profiles = profiles,
            onProfileClick = { showReactors = false; onProfileClick(it) },
            onDismiss = { showReactors = false },
        )
    }
    if (showReposters) {
        RepostersSheet(
            reposts = reposterPubkeys.distinct().map { RepostDetail(id = it, pubkey = it) },
            profiles = profiles,
            onProfileClick = { showReposters = false; onProfileClick(it) },
            onDismiss = { showReposters = false },
        )
    }
    if (showQuoters) {
        RepostersSheet(
            reposts = quoterPubkeys.distinct().map { RepostDetail(id = it, pubkey = it) },
            profiles = profiles,
            onProfileClick = { showQuoters = false; onProfileClick(it) },
            onDismiss = { showQuoters = false },
            title = "Quoted By",
            emptyText = "No quotes yet",
        )
    }

    if (showReport && onReport != null) {
        UGCReportDialog(
            onReport = { reason, description ->
                showReport = false
                onReport(reason, description)
            },
            onDismiss = { showReport = false },
        )
    }
    if (showBlockConfirm && onBlock != null) {
        AlertDialog(
            onDismissRequest = { showBlockConfirm = false },
            title = { Text("Block User") },
            text = { Text("Block this user? Their posts will be hidden from your feed.") },
            confirmButton = {
                TextButton(onClick = {
                    showBlockConfirm = false
                    onBlock()
                }) { Text("Block", color = ErrorRed) }
            },
            dismissButton = {
                TextButton(onClick = { showBlockConfirm = false }) { Text("Cancel") }
            },
        )
    }
}

// ── Expanded Layout ────────────────────────────────────────────
// iOS lines 229-364: 40pt avatar, header row, content, media, engagement bar.

@Composable
private fun ExpandedLayout(
    note: FeedNote,
    profile: FeedProfile?,
    profiles: Map<String, FeedProfile>,
    quotedNotes: Map<String, FeedNote>,
    onArticleClick: ((String) -> Unit)?,
    reactors: List<Pair<String, String>>,
    latestReactionDate: Date?,
    reposterPubkeys: List<String>,
    quoterPubkeys: List<String>,
    zappers: List<Pair<String, Long>>,
    noteType: VaultNoteType,
    onNoteClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReactorsClick: (() -> Unit)?,
    onRepostersClick: (() -> Unit)?,
    onQuotersClick: (() -> Unit)?,
) {
    // A repost is headed by whoever reposted it, with the original note in a
    // card below, as on iOS (NoteRow + RepostedNoteView). [FeedNote] unpacks a
    // repost to the original author, so the header reads [FeedNote.repostedBy].
    val reposter = note.repostedBy
    val headPubkey = reposter ?: note.pubkey
    val headProfile = if (reposter != null) profiles[reposter] else profile
    val displayName = headProfile?.bestName ?: "${headPubkey.take(8)}...${headPubkey.takeLast(4)}"

    // iOS: VStack(alignment: .leading, spacing: 10).padding(14)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        // Header: avatar + info row (iOS lines 239-284)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // 40dp avatar (iOS line 240-244)
            AvatarImage(
                url = headProfile?.pictureURL,
                pubkey = headPubkey,
                size = 40.dp,
                displayName = headProfile?.bestName,
                modifier = Modifier.clickable { onProfileClick(headPubkey) },
            )

            // iOS: VStack > HStack(spacing: 6) { name, badges, noteType, Spacer, time }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.weight(1f),
            ) {
                // Leading group (name + badges + note type) fills the row so the
                // timestamp pins flush-right. A single weighted child here avoids
                // the two-weight tug-of-war that left the time floating mid-row.
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.weight(1f),
                ) {
                    // Name (iOS line 249-251)
                    Text(
                        text = displayName,
                        color = PrimaryText,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 14.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )

                    if (reposter == null && note.isFromNostrVault) {
                        NostrVaultBadge(size = 12.dp, leadingGap = 6.dp)
                    }

                    Spacer(Modifier.width(6.dp))

                    // Reposted badge (iOS lines 253-261)
                    if (note.repostedBy != null) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Icon(
                                imageVector = NostrVaultIcons.Repost,
                                contentDescription = null,
                                tint = RepostGreen,
                                modifier = Modifier.size(10.dp),
                            )
                            Text(
                                text = "Reposted",
                                color = RepostGreen,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        }
                        Spacer(Modifier.width(6.dp))
                    }

                    // Reply badge (iOS lines 263-271)
                    if (note.isReply) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Icon(
                                imageVector = NostrVaultIcons.Reply,
                                contentDescription = null,
                                tint = LocalNostrVaultColors.current.primary.copy(alpha = 0.7f),
                                modifier = Modifier.size(10.dp),
                            )
                            Text(
                                text = "Reply",
                                color = LocalNostrVaultColors.current.primaryText.copy(alpha = 0.7f),
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        }
                        Spacer(Modifier.width(6.dp))
                    }

                    // Note type icon (iOS lines 273-275)
                    Icon(
                        imageVector = noteType.icon,
                        contentDescription = null,
                        tint = noteType.color,
                        modifier = Modifier.size(10.dp),
                    )
                }

                Spacer(Modifier.width(6.dp))

                // Timestamp (iOS lines 279-282)
                Text(
                    text = formatTimestamp(note.createdAt.time / 1000),
                    color = SecondaryText,
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    letterSpacing = 0.2.sp,
                )
            }
        }

        if (reposter != null) {
            RepostedNoteBlock(
                note = note,
                profile = profiles[note.pubkey],
                profiles = profiles,
                quotedNotes = quotedNotes,
                onArticleClick = onArticleClick,
                onNoteClick = onNoteClick,
                onProfileClick = onProfileClick,
            )
        } else {
            NoteBody(note, profiles, quotedNotes, onArticleClick, onNoteClick, onProfileClick)
        }

        // Engagement bar (iOS lines 338-345)
        InlineEngagementBar(
            reactors = reactors,
            latestReactionDate = latestReactionDate,
            reposterPubkeys = reposterPubkeys,
            quoterPubkeys = quoterPubkeys,
            zappers = zappers,
            profiles = profiles,
            onReactorsClick = onReactorsClick,
            onRepostersClick = onRepostersClick,
            onQuotersClick = onQuotersClick,
        )
    }
}

/** Text, media, link cards and quoted notes of a note (iOS NoteRow body). */
@Composable
private fun NoteBody(
    note: FeedNote,
    profiles: Map<String, FeedProfile>,
    quotedNotes: Map<String, FeedNote>,
    onArticleClick: ((String) -> Unit)?,
    onNoteClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
) {
    // A quoted live stream's own links leave the note: its card draws them (LiveNoteLinks).
    val liveHidden = remember(note.id, quotedNotes) {
        LiveNoteLinks.hidden(note.mediaURLs + note.linkURLs, note.quotedEventIds, quotedNotes)
    }
    val body = remember(note.content, liveHidden) {
        LiveNoteLinks.body(note.content, liveHidden, com.nostrvault.relay.HavenQuoteDecoder)
    }
    val shownMedia = note.mediaURLs - liveHidden

    // Content text (iOS lines 296-311)
    if (body.isNotBlank()) {
        // Each link's card sits where the link was written (iOS #1248).
        NoteTextWithLinkCards(
            content = body,
            cards = note.cardLinkURLs - liveHidden,
            emojis = note.customEmojis,
            boost = remember(note.content, note.tags) { com.nostrvault.data.podcast.BoostNote.find(note.tags, note.content) },
            profiles = profiles,
            mediaURLs = shownMedia.toSet(),
            onProfileClick = onProfileClick,
            onPlainTextClick = { onNoteClick(note.id) },
            lineHeight = 20.sp,
        )
    }

    // Media previews (iOS lines 314-330)
    if (shownMedia.isNotEmpty()) {
        MediaPreviewRow(urls = shownMedia, tags = note.tags, author = note.pubkey)
    }

    // Quoted events. This card already knew a quote existed — it suppressed
    // a link preview on exactly that condition — and then drew
    // nothing for it, so on the relay tab a quote was silently dropped.
    for (qid in note.quotedEventIds) {
        val quoted = quotedNotes[qid]
        if (quoted != null) {
            QuotedNoteCard(
                note = quoted,
                profile = profiles[quoted.pubkey],
                profiles = profiles,
                onClick = onNoteClick,
                onArticleClick = onArticleClick,
            )
        } else {
            QuotedNotePlaceholder(identifier = qid, onClick = onNoteClick)
        }
    }
}

/**
 * The note a repost points at, in its own card under the reposter's header:
 * the original author, when they posted it, and its body. iOS RepostedNoteView.
 * A bare repost whose original isn't loaded says so; tapping opens it.
 */
@Composable
private fun RepostedNoteBlock(
    note: FeedNote,
    profile: FeedProfile?,
    profiles: Map<String, FeedProfile>,
    quotedNotes: Map<String, FeedNote>,
    onArticleClick: ((String) -> Unit)?,
    onNoteClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
) {
    val name = profile?.bestName ?: "${note.pubkey.take(8)}...${note.pubkey.takeLast(4)}"
    val shape = RoundedCornerShape(8.dp)
    Column(
        verticalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(TertiaryGroupedBg)
            .border(BorderStroke(0.5.dp, lightOr(BorderHairline, Color(0xFF33333F))), shape)
            .padding(10.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            AvatarImage(
                url = profile?.pictureURL,
                pubkey = note.pubkey,
                size = 28.dp,
                displayName = profile?.bestName,
                modifier = Modifier.clickable { onProfileClick(note.pubkey) },
            )
            Text(
                text = name,
                color = PrimaryText,
                fontWeight = FontWeight.SemiBold,
                fontSize = 13.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false),
            )
            if (note.isFromNostrVault) NostrVaultBadge(size = 10.dp)
            Spacer(Modifier.weight(1f))
            note.originalCreatedAtSecs?.let {
                Text(
                    text = formatTimestamp(it),
                    color = SecondaryText,
                    fontSize = 10.sp,
                    fontFamily = FontFamily.Monospace,
                )
            }
        }
        if (note.content.isBlank() && note.mediaURLs.isEmpty()) {
            Text(
                text = "Tap to open the reposted note",
                color = SecondaryText,
                fontSize = 13.sp,
            )
        } else {
            NoteBody(note, profiles, quotedNotes, onArticleClick, onNoteClick, onProfileClick)
        }
    }
}

// ── Types ──────────────────────────────────────────────────────

enum class VaultNoteType(
    val label: String,
    val icon: androidx.compose.ui.graphics.vector.ImageVector,
    val color: Color,
) {
    MINE("My Note", NostrVaultIcons.Edit, Color(0xFF9B7EDE)),
    WHITELISTED("Whitelisted", NostrVaultIcons.Verified, Color(0xFF33CC99)),
    TAGGED("Tagged", NostrVaultIcons.TagIcon, Color(0xFF5E9FFF)),
}

/** [onLongPress] wherever the press lands, before what is inside sees it; the rest of that press does nothing else. */
private fun Modifier.longPressAnywhere(onLongPress: () -> Unit): Modifier = pointerInput(Unit) {
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
        try {
            withTimeout(viewConfiguration.longPressTimeoutMillis) {
                while (true) {
                    val change = awaitPointerEvent(PointerEventPass.Initial).changes.firstOrNull { it.id == down.id }
                    // Let go, or a scroll.
                    if (change == null || !change.pressed || (change.position - down.position).getDistance() > viewConfiguration.touchSlop) break
                }
            }
        } catch (_: PointerEventTimeoutCancellationException) {
            onLongPress()
            do {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                event.changes.forEach { it.consume() }
            } while (event.changes.any { it.pressed })
        }
    }
}
