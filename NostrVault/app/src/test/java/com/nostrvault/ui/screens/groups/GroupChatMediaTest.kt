package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.groups.GroupImeta
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Test

class GroupChatMediaTest {
    @Test fun extensionlessImetaLinksShowAsMedia() {
        val text = "look\nhttps://b.example/aaa\nhttps://b.example/bbb\nhttps://b.example/x.jpg https://b.example/y.mp4"
        val p = GroupChatMedia.parts(text, listOf(GroupImeta("https://b.example/aaa", false), GroupImeta("https://b.example/bbb", true)))
        assertEquals("look", p.text)
        assertEquals(listOf("https://b.example/aaa", "https://b.example/x.jpg"), p.images)
        assertEquals(listOf("https://b.example/bbb", "https://b.example/y.mp4"), p.videos)
    }

    @Test fun withoutImetaAnExtensionlessLinkStaysText() {
        val p = GroupChatMedia.parts("https://b.example/aaa", emptyList())
        assertEquals("https://b.example/aaa", p.text)
        assertEquals(emptyList<String>(), p.images)
    }

    @Test fun viewerLinkHintsVideosWithoutExtension() {
        assertEquals("https://b.example/bbb#.mp4", GroupChatMedia.viewerLink("https://b.example/bbb"))
        assertEquals("https://b.example/y.MOV", GroupChatMedia.viewerLink("https://b.example/y.MOV"))
        assertEquals("https://b.example/y.mp4?t=1", GroupChatMedia.viewerLink("https://b.example/y.mp4?t=1"))
    }

    @Test fun profilesForSenderAndMentioned() {
        val me = "e0".repeat(32); val a = "a1".repeat(32); val b = "b2".repeat(32)
        val np = HavenBridge.encodeNprofile(b)!!
        val m = GroupMessage("ab".repeat(32), a, "hi nostr:$np", 1, 9, isFromMe = false)
        assertEquals(listOf(a, b), GroupChatMedia.profilesFor(m))
        assertEquals(listOf(b), GroupChatMedia.profilesFor(m.copy(senderPubkey = me, isFromMe = true)))
    }
}
