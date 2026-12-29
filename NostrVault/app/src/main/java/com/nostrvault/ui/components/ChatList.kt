package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.ChatOlder
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.flow.first
import kotlin.math.abs

/** [chat]'s place, kept over a trip to another screen; a tapped search result opens at its message ([ChatOpenAt]). */
@Composable
internal fun rememberChatPlace(chat: Any): ChatPlace =
    rememberSaveable(chat, saver = ChatPlace.Saver) { ChatPlace().apply { goTo = ChatOpenAt.take(chat) } }

/**
 * The messages of a chat, private or in a group, in pages ([ChatPlace]).
 *
 * The list is laid out from the bottom up, so the end of the chat is its
 * resting place: the keyboard, a photo that loads or an older page on top
 * never moves what is being read, and staying at the end needs no scrolling
 * that the next message could cut short.
 *
 * [items] is oldest first. [onOldest] runs when the reader nears the oldest
 * message here; [older] says what is known about anything before it.
 */
@Composable
internal fun <T> ChatList(
    items: List<T>,
    rows: ChatRows<T>,
    place: ChatPlace,
    older: ChatOlder,
    onOldest: () -> Unit,
    onRetryOlder: () -> Unit,
    contentPadding: PaddingValues,
    modifier: Modifier = Modifier,
    listState: LazyListState = rememberLazyListState(),
    empty: @Composable (() -> Unit)? = null,
    row: @Composable (T) -> Unit,
) {
    val start = remember(items, place.window) { place.window.start(items, rows) }
    val shown = remember(items, start) { items.subList(start, items.size).asReversed() }

    // Before this change is laid out, so the end never shows a half-followed burst.
    SideEffect { if (place.update(items, rows)) listState.requestScrollToItem(0) }

    val slack = with(LocalDensity.current) { 48.dp.toPx() }
    LaunchedEffect(listState, place) {
        var moving = false
        snapshotFlow {
            listState.isScrollInProgress to listState.atEnd(slack)
        }.collect { (scrolling, end) ->
            // Only a scroll moves the reader; a message landing under them doesn't.
            if (scrolling || moving) place.moved(toEnd = end)
            moving = scrolling
        }
    }

    val nearTop by rememberUpdatedState<() -> Unit> {
        if (start > 0) place.window = place.window.older(items, rows) else if (items.isNotEmpty()) onOldest()
    }
    LaunchedEffect(listState, older) {
        snapshotFlow {
            val info = listState.layoutInfo
            info.totalItemsCount to ((info.visibleItemsInfo.lastOrNull()?.index ?: -1) >= info.totalItemsCount - NEAR_TOP)
        }.collect { (count, near) -> if (near && count > 0) nearTop() }
    }

    val goTo = place.goTo
    LaunchedEffect(goTo, items) {
        if (goTo == null) return@LaunchedEffect
        val window = place.window.upTo(items, rows, goTo) ?: return@LaunchedEffect
        place.window = window
        val from = window.start(items, rows)
        val index = items.size - 1 - items.indexOfFirst { rows.id(it) == goTo }
        // The longer window is composed first.
        snapshotFlow { listState.layoutInfo.totalItemsCount }.first { it >= items.size - from }
        place.moved(toEnd = false)
        // A third up from the bottom edge, so what came after it shows too.
        val up = -(listState.layoutInfo.viewportSize.height / 3)
        if (abs(index - listState.firstVisibleItemIndex) < 30) listState.animateScrollToItem(index, up) else listState.scrollToItem(index, up)
        place.moved(toEnd = listState.atEnd(slack))
        place.goTo = null
    }

    Box(modifier) {
        LazyColumn(
            state = listState,
            reverseLayout = true,
            contentPadding = contentPadding,
            // A chat shorter than the screen still starts at the top.
            verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.Top),
            modifier = Modifier.fillMaxSize().hideKeyboardOnDragDown(),
        ) {
            if (items.isEmpty() && empty != null) item(key = "empty") { empty() }
            items(shown, key = rows.id) { row(it) }
            if (items.isNotEmpty()) item(key = "older") { ChatOlderRow(if (start > 0) ChatOlder.MAYBE else older, onRetryOlder) }
        }
        if (place.hasNew) {
            NewMessagesButton(Modifier.align(Alignment.BottomCenter).padding(bottom = 10.dp)) {
                place.moved(toEnd = true)
                listState.requestScrollToItem(0)
            }
        }
    }
}

private fun LazyListState.atEnd(slack: Float) = firstVisibleItemIndex == 0 && firstVisibleItemScrollOffset <= slack

private const val NEAR_TOP = 10

@Composable
private fun NewMessagesButton(modifier: Modifier, onClick: () -> Unit) {
    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = LocalNostrVaultColors.current.primary,
        contentColor = OnAccent,
        shadowElevation = 4.dp,
        modifier = modifier.semantics { role = Role.Button },
    ) {
        Text("New messages \u2193", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 16.dp, vertical = 9.dp))
    }
}

/** Above the oldest message: loading, or a relay to ask again. Nothing once every relay said that's all. */
@Composable
private fun ChatOlderRow(older: ChatOlder, onRetry: () -> Unit) {
    when (older) {
        ChatOlder.LOADING -> Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp),
        ) {
            CircularProgressIndicator(Modifier.size(14.dp), color = SecondaryText, strokeWidth = 2.dp)
            Text("Loading older messages", color = SecondaryText, fontSize = 13.sp)
        }
        ChatOlder.UNANSWERED -> Row(
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text("There may be older messages. A relay didn't answer.", color = SecondaryText, fontSize = 13.sp, modifier = Modifier.weight(1f, fill = false))
            TextButton(onClick = onRetry) {
                Text("Try again", color = LocalNostrVaultColors.current.primaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        ChatOlder.MAYBE, ChatOlder.NONE -> Unit
    }
}
