package com.nostrvault.ui.components

import com.nostrvault.service.BookmarkEdit.Change
import com.nostrvault.service.BookmarkList.MenuState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The bookmark items in the ••• menus: the iPhone's words (BookmarkMenuItem.swift), the same in every place. */
class BookmarkItemsTest {
    private fun items(state: MenuState) = bookmarkItems(state).map { it.label to it.change }

    @Test fun theThreeMenus() {
        assertEquals(listOf("Bookmark" to Change.ADD, "Bookmark privately" to Change.MAKE_PRIVATE), items(MenuState.ADD))
        assertEquals(listOf("Remove Bookmark" to Change.REMOVE, "Make bookmark private" to Change.MAKE_PRIVATE), items(MenuState.REMOVE))
        assertEquals(listOf("Remove private bookmark" to Change.REMOVE_PRIVATE, "Make bookmark public" to Change.MAKE_PUBLIC), items(MenuState.PRIVATELY))
    }

    private fun source(path: String) = File("src/main/java/com/nostrvault/ui/$path").readText()

    @Test fun everyPlaceUsesTheSameItems() {
        for (path in listOf("components/notecard/NoteCard.kt", "screens/notedetail/HeroNoteCard.kt")) {
            val text = source(path)
            assertTrue(path, "rememberBookmarkActions(note)" in text && "addAll(bookmarkActions)" in text)
        }
        assertTrue("rememberBookmarkActions(entry)" in source("screens/vault/BookmarksScreen.kt"))
        assertTrue("addAll(bookmarkActions)" in source("components/VaultNoteCard.kt"))
    }

    /** Every other page's long-press menu stays as it was. */
    @Test fun onlyTheBookmarksPagePassesThemToTheVaultCard() {
        val passing = File("src/main/java").walk().filter { it.extension == "kt" && Regex("""bookmarkActions = bookmarkActions""").containsMatchIn(it.readText()) }
            .map { it.name }.toList()
        assertEquals(listOf("BookmarksScreen.kt"), passing)
        assertTrue("bookmarkActions: List<NoteAction> = emptyList()" in source("components/VaultNoteCard.kt"))
        assertTrue("if (bookmarkActions.isEmpty()) Modifier else Modifier.longPressAnywhere" in source("components/VaultNoteCard.kt"))
    }

    @Test fun aReadOnlySignInGetsNone() {
        val text = source("components/BookmarkAction.kt")
        assertTrue("if (!canSign) return emptyList()" in text)
        assertFalse("Bookmarked privately\"" in text)
    }
}
