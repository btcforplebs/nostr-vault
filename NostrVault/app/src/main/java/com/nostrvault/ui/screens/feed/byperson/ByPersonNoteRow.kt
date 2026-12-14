package com.nostrvault.ui.screens.feed.byperson

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.components.postRow
import com.nostrvault.ui.screens.feed.FeedFullNoteRow
import com.nostrvault.ui.screens.feed.FeedSheetState
import com.nostrvault.ui.screens.feed.FeedViewModel

/**
 * A note in By person, drawn as the Following feed draws it: the same row,
 * action bar and sheets (reply, repost/quote, like and hold to react, zap,
 * broadcast, the more menu's report, block and delete). The note must be
 * findable in the feed's note index for those to act on it; the view model
 * registers a person's notes there when they open (ByPersonViewModel.open).
 */
@Composable
internal fun ByPersonNoteRow(
    note: FeedNote,
    feed: FeedViewModel,
    sheets: FeedSheetState,
    profiles: Map<String, FeedProfile>,
    onNoteClick: (String) -> Unit,
    onArticleClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onReply: (String) -> Unit,
    onQuote: (String) -> Unit,
    /** A line opened inside a thread card: no card or parent preview of its own, as in Following. */
    insideCard: Boolean = false,
) {
    FeedFullNoteRow(
        note = note,
        viewModel = feed,
        allProfiles = profiles,
        onNoteClick = onNoteClick,
        onArticleClick = onArticleClick,
        onProfileClick = onProfileClick,
        onReply = onReply,
        onQuote = onQuote,
        onZap = feed::quickZap,
        onLongPressZap = { id -> sheets.zapNoteId = id },
        onNoLightningAddress = { sheets.showNoLightningAddress = true },
        onBroadcast = { id -> sheets.broadcastNoteId = id },
        onTrustWeb = { author -> sheets.trustWebAuthor = author },
        onReport = { id -> sheets.reportNoteId = id },
        onBlock = { id -> sheets.blockNoteId = id },
        onDelete = { id -> sheets.deleteNoteId = id },
        onLongPressLike = { id -> sheets.emojiPickerNoteId = id },
        showReplyContext = !insideCard,
        suppressCardStyling = insideCard,
        insideCard = insideCard,
        // iOS: 16pt sides, 12pt between rows, as Following's expanded rows.
        modifier = if (insideCard) Modifier else Modifier.postRow(horizontal = 16.dp, vertical = 6.dp),
    )
}
