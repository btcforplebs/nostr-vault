package com.nostrvault.ui.screens.feed.byperson

import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.FeedThread
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.ui.components.CondensedQuote
import com.nostrvault.ui.components.CondensedQuoteActions
import com.nostrvault.ui.components.FeedThreadCard
import com.nostrvault.ui.components.rememberFeedMuteCheck

/**
 * One person's notes in Threaded View: grouped as Following groups its feed
 * (FeedThreadGrouping, newest activity first), so a reply of theirs sits
 * under the start of its conversation. Null when [threaded] is off. A
 * blocked author's or muted post is never pulled in as a conversation's
 * start, as in the Hashtags feed. iOS `ByPersonView` threaded branch.
 */
@Composable
internal fun rememberPersonThreads(viewModel: ByPersonViewModel, notes: List<FeedNote>, threaded: Boolean): List<FeedThread>? {
    // A start fetched by a card lands in the parent cache: regroup then.
    val parents by viewModel.parentNotesCache.collectAsState()
    val mutes = rememberFeedMuteCheck()
    return remember(threaded, notes, parents, mutes) {
        if (!threaded) null else {
            val blocked = viewModel.blockedPubkeys()
            FeedThreadGrouping.withoutBlocked(
                FeedThreadGrouping.build(notes) { id ->
                    viewModel.findNote(id)?.takeIf { it.pubkey !in blocked && !mutes.hides(it) }
                },
                blocked,
                mutes::hides,
            ) { id -> viewModel.findNote(id) }
        }
    }
}

/** A conversation card, with Following's full note row as its open line. */
@Composable
internal fun PersonThreadCard(
    thread: FeedThread,
    viewModel: ByPersonViewModel,
    feed: com.nostrvault.ui.screens.feed.FeedViewModel,
    sheets: com.nostrvault.ui.screens.feed.FeedSheetState,
    profiles: Map<String, FeedProfile>,
    openNoteId: String?,
    openBoxes: com.nostrvault.ui.components.OpenPostBoxes,
    onOpenNoteChange: (String?) -> Unit,
    isExpanded: Boolean,
    onExpandedChange: (Boolean) -> Unit,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
) {
    // Lines are not all in the feed's note list; register one before a screen looks it up by id.
    val byId = remember(thread) { thread.entries.associate { it.note.id to it.note } }
    val withCache: ((String) -> Unit) -> (String) -> Unit = { then -> { id -> byId[id]?.let(viewModel::cacheNote); then(id) } }
    val openNote = withCache(onNoteClick)
    FeedThreadCard(
        thread = thread,
        profileFor = { pubkey -> profiles[pubkey] },
        profiles = profiles,
        openNoteId = openNoteId,
        onOpenNoteChange = onOpenNoteChange,
        isExpanded = isExpanded,
        onExpandedChange = onExpandedChange,
        onProfileClick = onProfileClick,
        // As Following's cards: the avatar menu and the trust map on a line.
        avatarMenu = com.nostrvault.ui.screens.feed.rememberFeedAvatarMenu(feed),
        onTrustWeb = { author -> sheets.trustWebAuthor = author },
        onOpenThread = { note -> viewModel.cacheNote(note); onNoteClick(note.id) },
        onFetchMissingNote = viewModel::fetchMissingNote,
        quotesFor = { note -> CondensedQuote.resolve(note) { viewModel.quotedNoteFor(it) } },
        quoteActions = CondensedQuoteActions(
            onOpen = openNote,
            onArticleClick = onArticleClick,
            onMissing = { id -> viewModel.fetchQuoted(listOf(id)) },
        ),
        // iOS: 12pt sides in threaded mode, 12pt between rows (as Following and Hashtags).
        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
        expandedRow = { note, _ -> openBoxes.Hold(note.id, openNoteId) {
            ByPersonNoteRow(note, feed, sheets, profiles, openNote, onArticleClick, onProfileClick,
                withCache(onReply), withCache(onQuote), insideCard = true)
        } },
    )
}
