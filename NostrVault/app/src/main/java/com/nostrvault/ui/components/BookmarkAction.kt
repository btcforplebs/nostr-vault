package com.nostrvault.ui.components

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.BookmarkRemove
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.LockOpen
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.BookmarkEdit
import com.nostrvault.service.BookmarkList
import com.nostrvault.service.BookmarkService
import com.nostrvault.ui.notification.LocalNotificationManager
import com.nostrvault.ui.notification.PillTone
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

@EntryPoint
@InstallIn(SingletonComponent::class)
interface BookmarkEntryPoint {
    fun bookmarkService(): BookmarkService
}

/** The app's [BookmarkService], for composables outside a view model. */
@Composable
fun rememberBookmarkService(): BookmarkService {
    val context = LocalContext.current
    return remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, BookmarkEntryPoint::class.java).bookmarkService()
    }
}

/**
 * The bookmark items in a note's or article's ••• menu: add it publicly or privately, move it between the two, or
 * remove it, each changing this one entry on the account's kind 10003 ([BookmarkService.change]). None for a read-only
 * sign-in, which can't sign the list. A repost acts on the original it shows. iOS `BookmarkMenuItem`.
 */
@Composable
fun rememberBookmarkActions(note: FeedNote): List<NoteAction> {
    // A repost of an article that was never unpacked holds the repost's tags, not the article's, so its d is
    // unknown and the coordinate would be wrong: no Bookmark there rather than one that points at nothing.
    if (note.kind == 6 && note.effectiveKind in 30000..39999 && note.tags.none { it.size >= 2 && it[0] == "d" }) return emptyList()
    return rememberBookmarkActions(BookmarkList.entry(note.effectiveEventId, note.effectiveAuthor, note.effectiveKind, note.tags))
}

/** The same items for a bookmark whose post may not be here. */
@Composable
fun rememberBookmarkActions(entry: BookmarkList.Entry): List<NoteAction> {
    val service = rememberBookmarkService()
    val canSign = rememberCanSign()
    val list by service.list.collectAsState()
    val saving by service.saving.collectAsState()
    val privateSet by service.privateSet.collectAsState()
    val lane = LocalNotificationManager.current
    LaunchedEffect(Unit) { service.refreshInBackground() }
    if (!canSign) return emptyList()
    return bookmarkItems(service.menuState(list, privateSet, entry)).map { item ->
        NoteAction(item.icon, item.label, enabled = entry !in saving) {
            service.change(entry, item.change) { outcome ->
                if (outcome.failed) lane.showFeedback(outcome.message(item.change), null, PillTone.ERROR)
                else lane.showFeedback(outcome.message(item.change), item.icon)
            }
        }
    }
}

internal data class BookmarkItem(val label: String, val icon: ImageVector, val change: BookmarkEdit.Change)

/** The items a note in [state] gets, in the iPhone's words and order. */
internal fun bookmarkItems(state: BookmarkList.MenuState): List<BookmarkItem> = when (state) {
    BookmarkList.MenuState.ADD -> listOf(
        BookmarkItem("Bookmark", Icons.Outlined.BookmarkBorder, BookmarkEdit.Change.ADD),
        BookmarkItem("Bookmark privately", Icons.Outlined.Lock, BookmarkEdit.Change.MAKE_PRIVATE),
    )
    BookmarkList.MenuState.REMOVE -> listOf(
        BookmarkItem("Remove Bookmark", Icons.Outlined.BookmarkRemove, BookmarkEdit.Change.REMOVE),
        BookmarkItem("Make bookmark private", Icons.Outlined.Lock, BookmarkEdit.Change.MAKE_PRIVATE),
    )
    BookmarkList.MenuState.PRIVATELY -> listOf(
        BookmarkItem("Remove private bookmark", Icons.Outlined.BookmarkRemove, BookmarkEdit.Change.REMOVE_PRIVATE),
        BookmarkItem("Make bookmark public", Icons.Outlined.LockOpen, BookmarkEdit.Change.MAKE_PUBLIC),
    )
}
