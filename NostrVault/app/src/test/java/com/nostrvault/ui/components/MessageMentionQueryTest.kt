package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MessageMentionQueryTest {
    private val me = "e0".repeat(32)
    private val alice = "a1".repeat(32)
    private val bob = "b2".repeat(32)
    private val stranger = "c3".repeat(32)
    private val profiles = mapOf(
        alice to FeedProfile(alice, name = "alice", displayName = "Alice Smith"),
        bob to FeedProfile(bob, name = "bob"),
        stranger to FeedProfile(stranger, name = "alfred"),
        me to FeedProfile(me, name = "al me"),
    )

    @Test
    fun `an at that starts a word opens the picker, an email doesn't`() {
        assertEquals(MessageMentionQuery.Active(3, 6, "al"), MessageMentionQuery.at("hi @al", 6))
        assertEquals(MessageMentionQuery.Active(0, 1, ""), MessageMentionQuery.at("@", 1))
        assertNull(MessageMentionQuery.at("foo@bar", 7))
        assertNull(MessageMentionQuery.at("@al bob", 7))
    }

    @Test
    fun `only the chat's members are offered, never you`() {
        val got = MessageMentionQuery.candidates(listOf(alice, bob, me), profiles, "al", me).map { it.pubkey }
        assertEquals(listOf(alice), got)
        val all = MessageMentionQuery.candidates(listOf(alice, bob, me), profiles, "", me).map { it.pubkey }
        assertEquals(listOf(alice, bob), all)
    }

    @Test
    fun `a pick puts in its nprofile and moves the caret past it`() {
        val ins = MessageMentionQuery.insertion(alice)!!
        assertTrue(ins.startsWith("nostr:nprofile1") && ins.endsWith(" "))
        assertEquals(alice, HavenBridge.decodeNprofilePubkey(ins.trim().removePrefix("nostr:")))
        val (text, caret) = MessageMentionQuery.apply("hi @al!", MessageMentionQuery.Active(3, 6, "al"), ins)
        assertEquals("hi $ins!", text)
        assertEquals(3 + ins.length, caret)
    }

    @Test
    fun `a group message tags who it mentions, once each`() {
        val ins = MessageMentionQuery.insertion(alice)!!
        val text = "hey $ins and ${ins}again nostr:${HavenBridge.encodeNpub(bob)}"
        assertEquals(listOf(alice, bob), MessageMentionQuery.groupPTags(text))
        val ref = GroupRef.make("wss://groups.example", "abc").refOrNull()!!
        assertEquals(
            listOf(listOf("h", "abc"), listOf("p", alice), listOf("p", bob)),
            GroupFrames.chatTags(ref, listOf(alice, bob, alice, "nothex")),
        )
        assertEquals(listOf(listOf("h", "abc")), GroupFrames.chatTags(ref))
    }

    @Test
    fun `the DM send path never adds mention p tags`() {
        // NIP-17: the p tags are the chat. DMThreadViewModel.insertMention only edits the text.
        val src = java.io.File("src/main/java/com/nostrvault/ui/screens/dm/DMThreadScreen.kt").readText()
        assertTrue(!src.contains("groupPTags"))
    }
}
