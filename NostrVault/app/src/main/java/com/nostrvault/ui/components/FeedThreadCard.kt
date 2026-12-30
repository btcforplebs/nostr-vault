package com.nostrvault.ui.components

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animate
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.stopScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.SubdirectoryArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.FeedThread
import com.nostrvault.data.model.FeedThreadEntry
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.LocalOledMode
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.MotionStage
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlin.math.abs
import kotlin.math.ceil

/** Three replies is enough to show a conversation is happening without letting one thread own the screen. */
internal const val COLLAPSED_REPLY_LIMIT = 3

/**
 * One conversation in the feed: a root note plus its replies, drawn as a
 * single card of condensed lines rather than one card per note.
 *
 * A tap means exactly what it means in the feed's other condensed layout:
 * the first tap opens that line in place into the full note with its action
 * bar, a second tap on the open note goes to the thread. Replying is one tap
 * from the timeline, and the gesture is the same one whichever condensed
 * layout you are in. Mirrors iOS `FeedThreadCard.swift`.
 *
 * @param expandedRow The full note row a tapped line opens into — callers
 *   pass the same `NoteCard(...)` call they already wire for the flat feed,
 *   so this card never needs to know about like/repost/zap/report/etc.
 */
@Composable
fun FeedThreadCard(
    thread: FeedThread,
    profileFor: (String) -> FeedProfile?,
    profiles: Map<String, FeedProfile> = emptyMap(),
    focusedNoteId: String? = null,
    openNoteId: String? = null,
    onOpenNoteChange: (String?) -> Unit = {},
    isExpanded: Boolean = false,
    onExpandedChange: (Boolean) -> Unit = {},
    onProfileClick: (String) -> Unit,
    /** A line's avatar opens this quick menu, as a full note's does. */
    avatarMenu: AvatarMenuActions? = null,
    onTrustWeb: ((String) -> Unit)? = null,
    onOpenThread: (FeedNote) -> Unit,
    onFetchMissingNote: (String) -> Unit = {},
    /** No relay returned the root after every fetch pass. */
    rootUnavailable: Boolean = false,
    /** Holds a tapped line in place in the feed; null outside the feed. */
    lineAnchor: ThreadLineAnchor? = null,
    /**
     * A bare repost as its line shows it: the note it reposted once that has
     * loaded, otherwise the repost and what to say instead of the text. The
     * feed passes the resolver its condensed rows use; any other note comes
     * back as it is.
     */
    bareRepostDisplay: @Composable (FeedNote) -> Pair<FeedNote, RepostPlaceholder?> = { it to null },
    /** The quotes a line's shown note makes, resolved against the caller's caches. */
    quotesFor: @Composable (FeedNote) -> List<CondensedQuote> = { emptyList() },
    /** Quotes draw under the lines only with these; the thread view leaves them out. */
    quoteActions: CondensedQuoteActions? = null,
    expandedRow: @Composable (note: FeedNote, depth: Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val themeColor = LocalNostrVaultColors.current.primary

    val shown = thread.entries.size > 1 && RevealedMutedThreads.isRevealed(thread.rootId)
    // Muted words fold into one row; the card draws the rest as if they weren't there.
    val mutedFold = rememberMutedThreadFold(thread)
    if (mutedFold?.whole == true) {
        ThreadCardFrame(modifier, shown) {
            MutedThreadRow(onShow = { RevealedMutedThreads.reveal(thread.rootId) })
        }
        return
    }
    val replies = if (mutedFold == null) thread.replies else thread.replies.filter { it.id !in mutedFold.hidden }
    // Only what is drawn, so the fold and the counts never speak of a hidden reply.
    val drawn = remember(thread, mutedFold) {
        if (mutedFold == null) thread else thread.copy(entries = thread.entries.filter { it.id !in mutedFold.hidden })
    }
    // Lines the fold leaves out that were open in it, kept until the reader
    // folds the card or it is built anew. Noted while the card is drawn, so a
    // plain set: writing it redraws nothing.
    val keptIds = remember { HashSet<String>() }
    val visibleReplies = if (!isExpanded && replies.size > COLLAPSED_REPLY_LIMIT) {
        // A reply or a new root can fold the open post away under its reader.
        // It stays, and once closed its line does: dropped at the tap that
        // closes it, the posts under it jumped. iOS #4167.
        if (openNoteId != null && drawn.openAfterFold(openNoteId, COLLAPSED_REPLY_LIMIT) == null) keptIds += openNoteId
        drawn.latestReplies(COLLAPSED_REPLY_LIMIT, keeping = keptIds)
    } else {
        replies
    }
    val hiddenReplyCount = replies.size - visibleReplies.size

    LaunchedEffect(thread.rootId, thread.root) {
        // The feed can hold replies whose root it never loaded. Fetch it so
        // the conversation gets its opening line.
        if (thread.root == null) {
            onFetchMissingNote(thread.rootId)
        }
    }

    val missingParents = thread.missingParentIds
    LaunchedEffect(thread.rootId, missingParents) {
        // A reply whose parent the feed never loaded sits under the root by
        // time; fetch the parent so the reply moves under the note it answers.
        for (id in missingParents) onFetchMissingNote(id)
    }

    fun directReplyCount(id: String): Int = drawn.entries.count { it.note.parentEventId == id }

    // ThreadCardLine only wires onTap on the condensed branch, which only
    // renders when this note is not the open one — so tapping always opens it;
    // going to the thread happens from the second tap on the *open* row instead
    // (wired into expandedRow's own onNoteClick by the caller).
    fun tapAction(note: FeedNote): () -> Unit = {
        lineAnchor?.lineTapped(note.id, openNoteId)
        onOpenNoteChange(note.id)
    }

    // While a tap opens or closes a line here, its spring sets the height
    // frame by frame; this one would trail behind it. It keeps the folds.
    val tapMoves by remember(thread, lineAnchor) { derivedStateOf { lineAnchor?.movesIn(thread) == true } }

    ThreadCardFrame(modifier, shown, resizes = !tapMoves) {
        val root = thread.root
        if (root != null) {
            ThreadCardLine(
                entry = FeedThreadEntry(root, 0),
                replyCount = directReplyCount(root.id),
                profileFor = profileFor,
                profiles = profiles,
                focusedNoteId = focusedNoteId,
                openNoteId = openNoteId,
                onProfileClick = onProfileClick,
                avatarMenu = avatarMenu,
                onTrustWeb = onTrustWeb,
                onTap = tapAction(root),
                lineAnchor = lineAnchor,
                bareRepostDisplay = bareRepostDisplay,
                quotesFor = quotesFor,
                quoteActions = quoteActions,
                expandedRow = expandedRow,
            )
        } else if (!rootUnavailable) {
            // A root no relay has, after every pass, gets no line at all: the
            // replies read as posts, rather than every such card announcing
            // what it can't show.
            MissingRootHeader()
        }

        if (hiddenReplyCount > 0) {
            ThreadFoldButton(
                // iOS arrow.turn.down.right (Icons.kt is the theme lane's file)
                icon = Icons.Filled.SubdirectoryArrowRight,
                title = "Show $hiddenReplyCount earlier ${if (hiddenReplyCount == 1) "reply" else "replies"}",
                themeColor = themeColor,
                onClick = { onExpandedChange(true) },
            )
        }

        val mutedRow: @Composable () -> Unit = {
            MutedThreadRow(
                onShow = { RevealedMutedThreads.reveal(thread.rootId) },
                modifier = Modifier.padding(start = condensedIndentWidth(mutedFold?.depth ?: 0)).padding(vertical = 4.dp),
            )
        }
        val mutedAt = mutedFold?.rowIndex(visibleReplies.map { it.id }) ?: -1
        visibleReplies.forEachIndexed { index, entry ->
            if (index == mutedAt) mutedRow()
            // Keyed, so a reply landing above an open one doesn't start it over.
            key(entry.note.id) {
                ThreadCardLine(
                    entry = entry,
                    replyCount = directReplyCount(entry.note.id),
                    profileFor = profileFor,
                    profiles = profiles,
                    focusedNoteId = focusedNoteId,
                    openNoteId = openNoteId,
                    onProfileClick = onProfileClick,
                    avatarMenu = avatarMenu,
                    onTrustWeb = onTrustWeb,
                    onTap = tapAction(entry.note),
                    lineAnchor = lineAnchor,
                    bareRepostDisplay = bareRepostDisplay,
                    quotesFor = quotesFor,
                    quoteActions = quoteActions,
                    expandedRow = expandedRow,
                )
            }
        }

        if (mutedAt == visibleReplies.size) mutedRow()

        if (isExpanded && replies.size > COLLAPSED_REPLY_LIMIT) {
            ThreadFoldButton(
                icon = Icons.Filled.KeyboardArrowUp, // iOS chevron.up
                title = "Show fewer replies",
                themeColor = themeColor,
                onClick = {
                    keptIds.clear()
                    // Closed here for every list: left open, the fold would keep it.
                    val open = drawn.openAfterFold(openNoteId, COLLAPSED_REPLY_LIMIT)
                    if (open != openNoteId) onOpenNoteChange(open)
                    onExpandedChange(false)
                },
            )
        }

        // Present only when there is a thread to open: FeedThreadGrouping
        // gives every reply-less note its own one-line thread, which is most
        // of a Global feed, and advertising "Open thread" there points at a
        // conversation that does not exist. The second tap on an open note
        // still reaches the thread screen for any note either way.
        val anchor = root ?: thread.replies.firstOrNull()?.note
        if (anchor != null && thread.replies.isNotEmpty()) {
            OpenThreadRow(onClick = { onOpenThread(anchor) })
        }
    }
}

/**
 * The card around a thread's lines. Opened with Show, its muted posts draw as
 * posts. [resizes] off leaves the height to whatever else is moving it.
 */
@Composable
private fun ThreadCardFrame(
    modifier: Modifier,
    shown: Boolean,
    resizes: Boolean = true,
    content: @Composable ColumnScope.() -> Unit,
) {
    val isOled = LocalOledMode.current
    val themeColor = LocalNostrVaultColors.current.primary
    val uncarded = isUncarded
    CompositionLocalProvider(LocalMutedThreadShown provides shown) {
        Column(
            modifier = modifier
                .then(if (resizes) Modifier.animateContentSize() else Modifier)
                .then(if (uncarded) Modifier else Modifier
                    .background(SecondaryGroupedBg, RoundedCornerShape(12.dp))
                    .border(
                        width = if (isOled) 1.dp else 0.5.dp,
                        color = themeColor.copy(alpha = if (isOled) 0.30f else 0.15f),
                        shape = RoundedCornerShape(12.dp),
                    ))
                .padding(vertical = 8.dp, horizontal = if (uncarded) 10.dp else 6.dp),
            // iOS FeedThreadCard: VStack(spacing: 2) between lines.
            verticalArrangement = Arrangement.spacedBy(2.dp),
            content = content,
        )
    }
}

@Composable
private fun OpenThreadRow(onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 22.dp, top = 2.dp)
            .clickable(onClick = onClick)
            .padding(vertical = 6.dp, horizontal = 10.dp),
    ) {
        Text(text = "Open thread", color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.weight(1f))
        Icon(
            NostrVaultIcons.Navigate,
            contentDescription = null,
            tint = SecondaryText,
            modifier = Modifier.size(11.dp),
        )
    }
}

@Composable
private fun ThreadCardLine(
    entry: FeedThreadEntry,
    replyCount: Int,
    profileFor: (String) -> FeedProfile?,
    profiles: Map<String, FeedProfile>,
    focusedNoteId: String?,
    openNoteId: String?,
    onProfileClick: (String) -> Unit,
    avatarMenu: AvatarMenuActions?,
    onTrustWeb: ((String) -> Unit)?,
    onTap: () -> Unit,
    lineAnchor: ThreadLineAnchor?,
    bareRepostDisplay: @Composable (FeedNote) -> Pair<FeedNote, RepostPlaceholder?>,
    quotesFor: @Composable (FeedNote) -> List<CondensedQuote>,
    quoteActions: CondensedQuoteActions?,
    expandedRow: @Composable (note: FeedNote, depth: Int) -> Unit,
) {
    val note = entry.note
    if (rememberHiddenByMutedWord(note)) {
        // Hidden only by a muted word: Show reveals it here, in its place.
        MutedWordLine(
            noteId = note.id,
            modifier = Modifier.padding(start = condensedIndentWidth(entry.depth)).padding(vertical = 4.dp),
        )
        return
    }
    // A line opened in place: the full note, its action bar, and the same
    // rail and indent the condensed line had, so nothing shifts sideways
    // under the tap. Tapping it again goes to the thread (wired by the
    // caller's expandedRow, which reuses onOpenThread as onNoteClick).
    val post = @Composable {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = condensedIndentWidth(entry.depth))
                .then(
                    if (entry.depth > 0) Modifier.threadRail(LocalNostrVaultColors.current.primary, LocalOledMode.current)
                    else Modifier,
                ),
        ) {
            expandedRow(note, entry.depth)
        }
    }
    val line = @Composable {
        // A bare kind-6 repost carries no text: show the note it reposted,
        // its text, media and time credited to its author, as the condensed
        // feed row does. It keeps the repost's id, so taps are unchanged.
        val (shown, placeholder) = bareRepostDisplay(note)
        CondensedNoteLine(
            note = shown,
            profile = profileFor(shown.pubkey),
            profiles = profiles,
            reposterProfile = shown.repostedBy?.let(profileFor),
            depth = entry.depth,
            isFocused = note.id == focusedNoteId,
            replyCount = replyCount,
            contentOverride = placeholder?.text,
            mediaURLs = shown.mediaURLs,
            onProfileClick = onProfileClick,
            avatarMenu = avatarMenu,
            onTrustWeb = onTrustWeb,
            onTap = onTap,
            // A bare repost shows its original's quotes.
            quotes = if (quoteActions != null) quotesFor(shown) else emptyList(),
            quoteActions = quoteActions,
        )
    }
    val isOpen = openNoteId == note.id
    if (lineAnchor == null) {
        if (isOpen) post() else line()
        return
    }
    val slot = remember(note.id) { LineSlot() }
    DisposableEffect(lineAnchor, note.id, slot) {
        lineAnchor.attach(note.id, slot)
        onDispose { lineAnchor.detach(note.id, slot) }
    }
    LineMorph(slot = slot, isOpen = isOpen, line = line, post = post)
}

@Composable
private fun MissingRootHeader() {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp),
    ) {
        Icon(
            imageVector = NostrVaultIcons.Chat,
            contentDescription = null,
            tint = LocalNostrVaultColors.current.primary.copy(alpha = 0.7f),
            modifier = Modifier.size(12.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = "Loading the start of this thread…",
            color = SecondaryText,
            fontSize = 12.sp,
        )
    }
}

@Composable
private fun ThreadFoldButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    themeColor: androidx.compose.ui.graphics.Color,
    onClick: () -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .padding(start = 22.dp, top = 2.dp)
            .clickable(onClick = onClick)
            .background(themeColor.copy(alpha = 0.1f), RoundedCornerShape(8.dp))
            .padding(vertical = 6.dp, horizontal = 10.dp),
    ) {
        Icon(icon, contentDescription = null, tint = themeColor, modifier = Modifier.size(11.dp))
        Spacer(Modifier.width(6.dp))
        Text(text = title, color = themeColor, fontSize = 12.sp, fontWeight = FontWeight.Bold)
    }
}

/**
 * A tap on a feed line, as one move on one spring ([Motion.tapOpen]): the line
 * opens, the open one closes, the list brings the tapped line to the tap line
 * (TapAnchor) and folded bars come back. There used to be four: the card's
 * height, the list's glide, a chase after the line for 600 ms, and the bars.
 * iOS: FeedTapOpen.swift.
 *
 * Every frame sets both heights and, knowing what the closing one above is
 * about to give up, scrolls by what is left to the line's place on the spring.
 * The place is absolute, so nothing adds up to a drift. A finger on the list
 * takes the scroll; the heights finish. Another tap starts from where all of
 * this is on screen.
 */
class ThreadLineAnchor(
    private val scope: CoroutineScope,
    private val listState: LazyListState,
    /** Moves the list now, inside the frame; a test puts its own list here. */
    private val scrollNow: (Float) -> Unit = { listState.dispatchRawDelta(it) },
) {
    /** The lines on screen, by note id. */
    private val slots = HashMap<String, LineSlot>()
    private val stage = MotionStage()

    /** The lines the running tap opens or closes. */
    private var movingIds by mutableStateOf(emptySet<String>())

    /** The list's top edge in root coordinates, inside its content padding: the tap line. */
    var viewportTop: Float = 0f

    val isMoving: Boolean get() = movingIds.isNotEmpty()

    internal fun movesIn(thread: FeedThread): Boolean =
        movingIds.any { id -> thread.entries.any { it.note.id == id } }

    internal fun attach(noteId: String, slot: LineSlot) { slots[noteId] = slot }

    internal fun detach(noteId: String, slot: LineSlot) {
        if (slots[noteId] === slot) slots.remove(noteId)
    }

    /** Call before the open note changes from [openId] to [noteId], in the same tap. */
    internal fun lineTapped(noteId: String, openId: String?) {
        val tapped = slots[noteId] ?: return ScrollChrome.expand(scope)
        if (tapped.move == null) tapped.move = LineMove(if (openId == noteId) 1f else 0f)
        openId?.let(slots::get)?.let { if (it.move == null) it.move = LineMove(1f) }
        val moving = slots.filterValues { it.move != null }
        moving.values.forEach { it.move?.head(open = it === tapped) }
        movingIds = moving.keys.toSet()
        val lines = moving.values.toList()
        stage.run(this, scope, onSettled = { settled(lines) }) { open(tapped, lines) }
    }

    private suspend fun CoroutineScope.open(tapped: LineSlot, lines: List<LineSlot>) {
        // The bars' share of the move: a finger scrolling ends it early.
        val bars = Job(coroutineContext[Job])
        try {
            ScrollChrome.handTo(bars)
            var scrolls = stopList()
            // The post is built and measured in this frame; the spring's clock starts after it.
            withFrameNanos { }
            val startTop = tapped.top
            val startBars = ScrollChrome.progress
            val step = { p: Float ->
                if (listState.isScrollInProgress) scrolls = false
                // Only lines still laid out: one that closed its way off the
                // top gives up nothing more below it, and its height is stale.
                val above = lines.filter { it !== tapped && isLaidOut(it) && it.top < tapped.top }
                val shift = above.sumOf { s -> s.heightAt(s.move?.opennessAt(p) ?: 0f) - s.height }
                lines.forEach { it.move?.step(p) }
                if (bars.isActive) ScrollChrome.carry(startBars * (1f - p))
                if (scrolls && !startTop.isNaN()) {
                    val by = scrollFor(tapped.top + shift, startTop, viewportTop, p)
                    if (abs(by) >= 0.5f) scrollNow(by)
                }
            }
            if (!Motion.isReduced) animate(0f, 1f, animationSpec = Motion.tapOpen()) { p, _ -> step(p) }
            // Reduce Motion goes straight here. Twice, as the room under the
            // last rows (keepsTapRoom) may only have arrived in between.
            repeat(2) { withFrameNanos { step(1f) } }
        } finally {
            bars.cancel()
        }
    }

    /**
     * Don't give the feed list a Compose cache window: it keeps the slots of
     * rows that left the screen, so a closed line would still count here and
     * the tapped post would stop short of the tap line again.
     */
    private fun isLaidOut(slot: LineSlot): Boolean = slots.values.any { it === slot }

    /** Ends a scroll of the app's own that is still running. False if a finger has the list. */
    private suspend fun stopList(): Boolean {
        if (!listState.isScrollInProgress) return true
        return try {
            listState.stopScroll()
            true
        } catch (e: CancellationException) {
            currentCoroutineContext().ensureActive()
            false
        }
    }

    private fun settled(lines: List<LineSlot>) {
        lines.forEach { it.move = null }
        movingIds = emptySet()
    }

    /** The room under the last row, in px: just what the open line needs to reach the tap line. */
    var room by mutableIntStateOf(0)
        private set

    /** What [room] comes down to once nothing moves. */
    private var roomAtRest = 0

    /**
     * Sizes [room] for the open line. [rowsEnd] is where the last row ends, or
     * null while it is below the screen; [listEnd] is where the list ends,
     * above its bottom padding. Both in root coordinates. It counts the
     * heights the lines are on their way to, and during a move it only grows:
     * less room before the post has grown into it would pull the list back
     * down. Call it again when the move ends, to trim what is left over.
     */
    internal fun fitRoom(openId: String, rowsEnd: Float?, listEnd: Float) {
        // Off screen, what it needs stays as it was.
        slots[openId]?.takeIf { !it.top.isNaN() }?.let { roomAtRest = roomNeeded(it, rowsEnd, listEnd) }
        room = if (isMoving) maxOf(room, roomAtRest) else roomAtRest
    }

    private fun roomNeeded(line: LineSlot, rowsEnd: Float?, listEnd: Float): Int {
        val growth = slots.values.filter { it.top >= line.top }
            .sumOf { s -> s.move?.let { s.heightAt(if (it.opens) 1f else 0f) - s.height } ?: 0 }
        return roomFor(viewportTop, line.top, (rowsEnd ?: listEnd) + growth, listEnd)
    }

    internal companion object {
        /** What is missing below a line at [top] for it to reach [tapLine], with rows down to [rowsEnd]. */
        fun roomFor(tapLine: Float, top: Float, rowsEnd: Float, listEnd: Float): Int =
            ceil((listEnd - tapLine) - (rowsEnd - top)).toInt().coerceAtLeast(0)

        /** How far to scroll a line that would sit at [top], for its place at [p] on the way from [start] to [end]. */
        fun scrollFor(top: Float, start: Float, end: Float, p: Float): Float = top - (start + (end - start) * p)
    }
}
