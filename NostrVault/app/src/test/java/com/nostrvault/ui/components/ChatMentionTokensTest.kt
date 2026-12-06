package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ChatMentionTokensTest {
    private val alice = "a1".repeat(32)
    private val al = "a2".repeat(32)
    private val bob = "b2".repeat(32)
    private val enc: (String) -> String? = { "nprofile_$it" }

    @Test fun nameOfPrefersDisplayNameThenNameThenKey() {
        assertEquals("Alice Smith", ChatMentionTokens.nameOf(alice, FeedProfile(alice, name = "alice", displayName = "Alice Smith")))
        assertEquals("bob", ChatMentionTokens.nameOf(bob, FeedProfile(bob, name = "bob", displayName = " ")))
        assertEquals(bob.take(8), ChatMentionTokens.nameOf(bob, null))
    }

    @Test fun sameNameForTwoPeopleGetsAKeySuffix() {
        val map = mutableMapOf<String, String>()
        val a = ChatMentionTokens.token("Al", alice, map).also { map[it] = alice }
        val b = ChatMentionTokens.token("Al", al, map).also { map[it] = al }
        assertEquals("@Al", a)
        assertEquals("@Al·${al.take(8)}", b)
        assertEquals("@Al", ChatMentionTokens.token("Al", alice, map))
        assertEquals("@${bob.take(8)}", ChatMentionTokens.token("  ", bob, map))
        assertEquals("@Two lines", ChatMentionTokens.token("Two\n lines", bob, map))
    }

    @Test fun resolveSwapsWholeTokensLongestFirst() {
        val map = mapOf("@Al" to al, "@Alice Smith" to alice)
        val r = ChatMentionTokens.resolve("hi @Alice Smith and @Al, not bob@Al or @Alfred or @Al_x", map, enc)
        assertEquals("hi nostr:nprofile_$alice and nostr:nprofile_$al, not bob@Al or @Alfred or @Al_x", r.content)
        assertEquals(listOf(alice, al), r.pubkeys)
    }

    @Test fun resolveLeavesSuffixedAndEditedTokensAlone() {
        val map = mapOf("@Al" to alice, "@Al·${al.take(8)}" to al)
        val r = ChatMentionTokens.resolve("@Al·${al.take(8)} @Al @Al-2", map, enc)
        assertEquals("nostr:nprofile_$al nostr:nprofile_$alice @Al-2", r.content)
        // Edited away: goes out as typed.
        assertEquals("@Ali", ChatMentionTokens.resolve("@Ali", mapOf("@Al" to alice), enc).content)
    }

    @Test fun resolveHandlesRegexCharactersInNamesAndDollarSigns() {
        val map = mapOf("@a.b (\$x)" to alice)
        assertEquals("nostr:nprofile_$alice!", ChatMentionTokens.resolve("@a.b (\$x)!", map, enc).content)
        assertEquals("@aXb (\$x)", ChatMentionTokens.resolve("@aXb (\$x)", map, enc).content)
    }

    @Test fun unencodableKeyStaysAsTyped() {
        val r = ChatMentionTokens.resolve("@Al hi", mapOf("@Al" to "zz"), { null })
        assertEquals("@Al hi", r.content)
        assertTrue(r.pubkeys.isEmpty())
    }

    @Test fun realNprofileRoundTrips() {
        val r = ChatMentionTokens.resolve("@Al", mapOf("@Al" to alice)) { HavenBridge.encodeNprofile(it, listOf("wss://relay.example")) }
        assertTrue(r.content.startsWith("nostr:nprofile1"))
        assertEquals(listOf(alice), NostrMentions.mentionedPubkeys(r.content).map { it.lowercase() })
    }

    @Test fun insertPutsTokenAndSpaceAtTheQuery() {
        val (text, caret) = ChatMentionTokens.insert("hi @al!", MessageMentionQuery.Active(3, 6, "al"), "@Alice")
        assertEquals("hi @Alice !", text)
        assertEquals(10, caret)
    }

    @Test fun dragHideCountsOnlyDownwardPull() {
        assertEquals(10f, DragHide.next(0f, 10f))
        assertEquals(25f, DragHide.next(10f, 15f))
        assertEquals(0f, DragHide.next(25f, -1f))
    }
}
