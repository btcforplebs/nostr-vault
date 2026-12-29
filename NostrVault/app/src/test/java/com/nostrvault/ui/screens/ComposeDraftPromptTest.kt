package com.nostrvault.ui.screens

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** iOS ComposeView.handleCancelTapped: only text worth keeping asks to be saved. */
class ComposeDraftPromptTest {

    @Test
    fun `empty or whitespace closes without asking`() {
        assertFalse(composeNeedsDraftPrompt(""))
        assertFalse(composeNeedsDraftPrompt("   \n  "))
    }

    @Test
    fun `a short single word closes without asking`() {
        assertFalse(composeNeedsDraftPrompt("gm"))
        assertFalse(composeNeedsDraftPrompt("  1234567890  "))
    }

    @Test
    fun `two words ask`() {
        assertTrue(composeNeedsDraftPrompt("gm all"))
    }

    @Test
    fun `one long word asks`() {
        assertTrue(composeNeedsDraftPrompt("12345678901"))
    }

    @Test
    fun `a photo on its own asks`() {
        assertTrue(composeNeedsDraftPrompt("", attachments = 1))
        assertTrue(composeNeedsDraftPrompt("gm", attachments = 2))
    }

    @Test
    fun `the question says which photos a draft can't keep`() {
        assertNull(composeLeftOutOfDraft(0))
        assertTrue(composeLeftOutOfDraft(1)!!.startsWith("One photo or video hasn't finished"))
        assertTrue(composeLeftOutOfDraft(3)!!.startsWith("3 photos or videos haven't finished"))
        assertTrue(composeLeftOutOfDraft(1, savesAnything = false)!!.contains("nothing to save"))
    }
}
