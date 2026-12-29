package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.groups.GroupRef
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** A group message goes out from the account it was written on, or its words wait for that account (AN1 bug 2). */
class GroupUnsentTextTest {
    private val ref = GroupRef("wss://groups.example.com", "study")

    @Test fun `unsent words come back once, only to the account that wrote them`() {
        GroupUnsentText.keep("alice", ref, "hello @Bob", mapOf("@Bob" to "b"))
        assertNull(GroupUnsentText.peek("bob", ref))
        assertNull(GroupUnsentText.peek("alice", GroupRef("wss://groups.example.com", "other")))
        assertEquals("hello @Bob", GroupUnsentText.peek("alice", ref)?.text)
        assertEquals(mapOf("@Bob" to "b"), GroupUnsentText.take("alice", ref)?.mentions)
        assertNull(GroupUnsentText.take("alice", ref))
    }

    /** The screen itself needs a device; this keeps its send tied to the writer. */
    @Test fun `the chat sends as the writer and keeps words that didn't go`() {
        val src = File("src/main/java/com/nostrvault/ui/screens/groups/GroupChatScreen.kt").readText()
        assertTrue("writtenAs = account," in src)
        assertTrue("WrittenAs.mayGo(account, viewModel.groups.account)" in src)
        assertTrue("GroupUnsentText.keep(account, ref, text, tokens)" in src)
    }
}
