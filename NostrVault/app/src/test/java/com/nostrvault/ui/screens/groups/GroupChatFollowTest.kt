package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.groups.GroupMessage
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A new group message must not pull down a reader who is on older ones. */
class GroupChatFollowTest {
    private fun message(id: String, at: Long, mine: Boolean = false) =
        GroupChatItem.Message(GroupMessage(id = id, senderPubkey = "p", content = "", createdAt = at, kind = 9, isFromMe = mine))

    @Test fun `at the end, a new message scrolls`() =
        assertTrue(GroupChatFollow.follows("b", "a", readerAtEnd = true, ownIsNew = false))

    @Test fun `reading older ones, a new message leaves you there`() =
        assertFalse(GroupChatFollow.follows("b", "a", readerAtEnd = false, ownIsNew = false))

    @Test fun `your own message scrolls from anywhere`() =
        assertTrue(GroupChatFollow.follows("b", "a", readerAtEnd = false, ownIsNew = true))

    @Test fun `an older message landing above moves nothing`() =
        assertFalse(GroupChatFollow.follows("b", "b", readerAtEnd = true, ownIsNew = false))

    @Test fun `opening the chat goes to the end`() =
        assertTrue(GroupChatFollow.follows("a", null, readerAtEnd = true, ownIsNew = false))

    @Test fun `an empty chat has nowhere to go`() =
        assertFalse(GroupChatFollow.follows(null, null, readerAtEnd = true, ownIsNew = false))

    @Test fun `your newest is new, also when sent in the same second`() {
        assertTrue(GroupChatFollow.isNewOwn(message("b", 10, mine = true), "a", 10))
        assertFalse(GroupChatFollow.isNewOwn(message("b", 10, mine = true), "b", 10))
    }

    @Test fun `deleting your last message does not make the one before it new`() =
        assertFalse(GroupChatFollow.isNewOwn(message("a", 5, mine = true), "b", 10))

    @Test fun `only your own messages count as yours`() {
        assertTrue(GroupChatFollow.isMine(message("a", 1, mine = true)))
        assertFalse(GroupChatFollow.isMine(message("a", 1)))
    }
}
