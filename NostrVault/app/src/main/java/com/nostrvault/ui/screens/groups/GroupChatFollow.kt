package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * Which new messages scroll a group chat to its end: any while the reader is
 * at the end, only their own while they read older ones. As private messages
 * do (DMThreadFollow).
 */
internal object GroupChatFollow {
    fun follows(newestId: String?, seenNewestId: String?, readerAtEnd: Boolean, ownIsNew: Boolean): Boolean =
        newestId != null && (ownIsNew || (newestId != seenNewestId && readerAtEnd))

    /** [own] was sent after [seen]. An older one is what a delete leaves as your last: not new. */
    fun isNewOwn(own: GroupChatItem?, seenId: String?, seenAt: Long): Boolean =
        own != null && own.id != seenId && own.createdAt >= seenAt

    fun isMine(item: GroupChatItem): Boolean = item !is GroupChatItem.Message || item.message.isFromMe
}

/**
 * Scrolls [listState] to the newest of [items] by [GroupChatFollow]'s rule. The
 * reader leaves the end by scrolling away from it, or by a jump to a quoted
 * message, and is back once a scroll stops there. Kept over a trip to another
 * screen, so coming back leaves them where they were.
 */
@Composable
internal fun FollowNewestGroupMessage(listState: LazyListState, items: List<GroupChatItem>) {
    var readerAtEnd by rememberSaveable { mutableStateOf(true) }
    var seenNewest by rememberSaveable { mutableStateOf<String?>(null) }
    var seenOwn by rememberSaveable { mutableStateOf<String?>(null) }
    var seenOwnAt by rememberSaveable { mutableStateOf(0L) }
    // Our own scroll is on; one cut short by the next message is not the reader leaving.
    val ours = remember { booleanArrayOf(false) }

    LaunchedEffect(listState) {
        // How many rows there were when the scroll began: a message landing
        // during a small drag at the end does not count as leaving it.
        var rows = 0
        snapshotFlow { listState.isScrollInProgress }.collect { scrolling ->
            if (scrolling) rows = listState.layoutInfo.totalItemsCount
            else if (rows > 0 && !ours[0]) readerAtEnd = listState.showsEndOf(rows)
        }
    }

    val newest = items.lastOrNull()?.id
    val own = items.lastOrNull(GroupChatFollow::isMine)
    LaunchedEffect(newest, own?.id) {
        val first = seenNewest == null
        val ownIsNew = GroupChatFollow.isNewOwn(own, seenOwn, seenOwnAt)
        // Our last scroll was cut short by this change: finish it.
        val cutShort = ours[0]
        ours[0] = false
        val follows = GroupChatFollow.follows(newest, seenNewest.takeUnless { cutShort }, readerAtEnd, ownIsNew && !first)
        if (newest != null) seenNewest = newest
        if (own != null) { seenOwn = own.id; seenOwnAt = own.createdAt }
        if (!follows) return@LaunchedEffect
        // A finger on the list keeps it; only your own message takes over.
        if (listState.isScrollInProgress && !cutShort && !ownIsNew) return@LaunchedEffect
        readerAtEnd = true
        ours[0] = true
        try {
            // The spacer under the last message, so all of a tall one shows. +1 for the "top" spacer.
            val end = items.size + 1
            if (first) listState.scrollToItem(end) else listState.animateScrollToItem(end)
            ours[0] = false
        } catch (e: CancellationException) {
            // Throws on when the next message replaced this effect: it scrolls on from here.
            currentCoroutineContext().ensureActive()
            // Otherwise a finger or a quote jump took the list.
            ours[0] = false
            readerAtEnd = false
        }
    }
}

/** The last message of a list of [rows] is on screen, at least in part. The row after it is the bottom spacer. */
private fun LazyListState.showsEndOf(rows: Int): Boolean =
    (layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0) >= rows - 2
