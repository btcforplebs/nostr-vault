package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Group chat replies (NIP-C7 `q`), the same tags Apple's GroupReply writes and reads. */
class GroupReplyTest {
    private val parent = "a".repeat(64)
    private val them = "c".repeat(64)
    private val me = "b".repeat(64)
    private val relay = "wss://groups.example.com"

    @Test fun replyTagsAQAndThePersonReplied() {
        assertEquals(listOf(listOf("q", parent, relay, them), listOf("p", them)), GroupReply.tags(parent, them, relay, me))
    }

    @Test fun replyToYourselfAddsNoP() {
        assertEquals(listOf(listOf("q", parent, relay, me.uppercase())), GroupReply.tags(parent, me.uppercase(), relay, me))
    }

    @Test fun parentFromQThenFromEMarkedReply() {
        assertEquals(parent, GroupReply.parentId(listOf(listOf("h", "g"), listOf("q", parent.uppercase(), relay))))
        assertEquals(parent, GroupReply.parentId(listOf(listOf("e", parent, relay, "reply"))))
        val q = "d".repeat(64)
        assertEquals(q, GroupReply.parentId(listOf(listOf("e", parent, relay, "reply"), listOf("q", q))))
    }

    @Test fun addressQuotesAndPlainEAreNotReplies() {
        assertNull(GroupReply.parentId(listOf(listOf("q", "30023:$them:post"))))
        assertNull(GroupReply.parentId(listOf(listOf("e", parent, relay, "root"))))
        assertNull(GroupReply.parentId(listOf(listOf("e", parent))))
        assertNull(GroupReply.parentId(emptyList()))
    }

    @Test fun messageFromEventCarriesItsParent() {
        val ref = GroupRef(relay, "g1")
        val ev = GroupWireEvent.of("1".repeat(64), them, 5, GroupKinds.CHAT, listOf(listOf("h", "g1"), listOf("q", parent, relay, me)), "ok")
        assertEquals(parent, GroupMessage.from(ev, ref, me)?.replyTo)
    }

    @Test fun previewIsTheFirstLineShort() {
        assertEquals("hello", GroupReply.preview("hello\nsecond line"))
        assertEquals("x".repeat(80) + "…", GroupReply.preview("x".repeat(120)))
        assertEquals("Photo", GroupReply.preview("https://example.com/a.jpg"))
        assertEquals("", GroupReply.preview(""))
    }
}
