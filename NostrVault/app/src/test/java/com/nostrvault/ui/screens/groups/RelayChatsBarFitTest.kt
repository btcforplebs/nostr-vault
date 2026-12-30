package com.nostrvault.ui.screens.groups

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The bar over a relay's chats: a long relay name takes the room of the word Feed (tablet, 3.5.4 (180) walk). */
class RelayChatsBarFitTest {
    @Test fun `a tablet's narrow list gives a long name the word's room`() =
        assertFalse(RelayChatsBarFit.showsFeedWord(barDp = 341f, nameDp = 170f, wordDp = 34f))

    @Test fun `a name that fits leaves the word`() {
        assertTrue(RelayChatsBarFit.showsFeedWord(barDp = 411f, nameDp = 60f, wordDp = 34f))
        assertTrue(RelayChatsBarFit.showsFeedWord(barDp = 600f, nameDp = 170f, wordDp = 34f))
    }

    @Test fun `the word goes once the name would be cut`() {
        assertTrue(RelayChatsBarFit.showsFeedWord(barDp = 400f, nameDp = 94f, wordDp = 34f))
        assertFalse(RelayChatsBarFit.showsFeedWord(barDp = 400f, nameDp = 95f, wordDp = 34f))
    }
}
