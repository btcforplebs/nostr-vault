package com.nostrvault.ui.screens.groups

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * A photo pasted into the group box (text menu or the keyboard's clipboard) goes to the tray, as in DMs
 * (DMMessageField). Only the state-based text field takes one, so the draft must stay a TextFieldState and the
 * box must keep its image receiver. Source-level because the Compose tree needs a device.
 */
class GroupComposerPasteTest {
    private val dir = "src/main/java/com/nostrvault/ui/screens/groups"
    private val composer = File("$dir/GroupComposer.kt").readText()
    private val screen = File("$dir/GroupChatScreen.kt").readText()

    @Test fun boxIsStateBasedAndTakesPhotos() {
        assertTrue("box must be TextField(state = …)", composer.contains("TextField(\n                state = draft"))
        assertTrue("box must keep its contentReceiver", composer.contains(".contentReceiver {"))
        assertTrue("receiver must take images", composer.contains("hasMediaType(MediaType.Image)"))
        assertTrue("first photo goes to onPasteImage", composer.contains("photo?.let(onPasteImage)"))
        assertFalse("a value-based TextField takes no photo", composer.contains("onValueChange"))
    }

    @Test fun draftIsATextFieldStateWiredToThePaste() {
        assertTrue(screen.contains("val draft = rememberTextFieldState()"))
        assertFalse(screen.contains("TextFieldValue"))
        assertTrue("pasted photo goes through pastePhoto, not while sending", screen.contains("onPasteImage = { uri -> if (!sending) pastePhoto(uri) }"))
        assertTrue("+ menu Paste uses the same path", screen.contains("onPaste = ::pastePhoto"))
    }

    @Test fun mentionPickerStillReadsAndSetsTheCaret() {
        assertTrue(screen.contains("caret = draft.selection.end"))
        assertTrue(screen.contains("draft.edit { replace(0, length, text); selection = TextRange(caret) }"))
    }
}
