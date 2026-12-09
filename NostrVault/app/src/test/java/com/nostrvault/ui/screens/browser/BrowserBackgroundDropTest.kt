package com.nostrvault.ui.screens.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BrowserBackgroundDropTest {
    private val page = "https://example.com/a"

    @Test fun dropsAnOpenPage() {
        assertEquals(page, BrowserBackgroundDrop.pageToDrop(page, closed = false, minimized = false, alreadyDropped = false))
    }

    @Test fun keepsAMinimizedPlayingPage() {
        assertNull(BrowserBackgroundDrop.pageToDrop(page, closed = false, minimized = true, alreadyDropped = false))
    }

    @Test fun leavesClosedDroppedAndBlankPagesAlone() {
        assertNull(BrowserBackgroundDrop.pageToDrop(page, closed = true, minimized = false, alreadyDropped = false))
        assertNull(BrowserBackgroundDrop.pageToDrop(page, closed = false, minimized = false, alreadyDropped = true))
        assertNull(BrowserBackgroundDrop.pageToDrop(null, closed = false, minimized = false, alreadyDropped = false))
        assertNull(BrowserBackgroundDrop.pageToDrop("about:blank", closed = false, minimized = false, alreadyDropped = false))
        assertNull(BrowserBackgroundDrop.pageToDrop("data:text/html,x", closed = false, minimized = false, alreadyDropped = false))
    }

    @Test fun reopenStepsBackOverTheBlankPage() {
        assertEquals(BrowserBackgroundDrop.Reopen.GoBack, BrowserBackgroundDrop.reopen(page, "about:blank", page))
    }

    @Test fun reopenLoadsWhenHistoryMoved() {
        assertEquals(BrowserBackgroundDrop.Reopen.Load(page), BrowserBackgroundDrop.reopen(page, "about:blank", "https://other"))
        assertEquals(BrowserBackgroundDrop.Reopen.Load(page), BrowserBackgroundDrop.reopen(page, null, null))
    }

    @Test fun forwardSkipsTheBlankPage() {
        assertFalse(BrowserBackgroundDrop.canGoForwardTo("about:blank"))
        assertFalse(BrowserBackgroundDrop.canGoForwardTo(null))
        assertTrue(BrowserBackgroundDrop.canGoForwardTo(page))
    }
}
