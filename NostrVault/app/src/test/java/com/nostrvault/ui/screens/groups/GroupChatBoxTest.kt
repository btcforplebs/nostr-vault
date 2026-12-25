package com.nostrvault.ui.screens.groups

import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.saveable.SaverScope
import com.nostrvault.ui.screens.BlossomMediaItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Photos, the reply and picked names in a group chat's box outlive a page opened on top of it. */
class GroupChatBoxTest {
    private fun photo() = GroupMediaSender.Item.Hosted(
        BlossomMediaItem(
            sha256 = "1".repeat(64), displayUrl = "https://media.example.com/1.jpg", localFile = null,
            mimeType = "image/jpeg", size = 1, uploaded = 1, lastModified = null, isLocal = false,
        ),
    )

    @Test fun `picked names are saved with the text`() {
        val picked = mutableStateMapOf("@Alice" to "a".repeat(64), "@Bob Smith" to "b".repeat(64))
        val saved = with(GroupChatBox.MentionsSaver) { SaverScope { true }.save(picked) }!!
        assertEquals(picked.toMap(), GroupChatBox.MentionsSaver.restore(saved)!!.toMap())
    }

    @Test fun `leaving the chat empties the tray, but not under a send`() {
        val box = GroupChatBox()
        box.tray.add(listOf(photo()), nip04 = false)
        box.sending = true
        box.onCleared()
        assertTrue(box.left)
        assertEquals("the send still needs them", 1, box.tray.items.value.size)
        val idle = GroupChatBox()
        idle.tray.add(listOf(photo()), nip04 = false)
        idle.onCleared()
        assertTrue(idle.tray.isEmpty)
    }

    /** The screen itself needs a device; this keeps its state in the box, which a page on top doesn't clear. */
    @Test fun `the chat keeps nothing of the message in the page`() {
        val src = File("src/main/java/com/nostrvault/ui/screens/groups/GroupChatScreen.kt").readText()
        for (line in listOf("val tray = box.tray", "var replyingTo by box::replyingTo", "var sending by box::sending", "rememberSaveable(saver = GroupChatBox.MentionsSaver)")) {
            assertTrue(line, line in src)
        }
        assertTrue("remember { DMAttachmentTray" !in src)
    }
}
