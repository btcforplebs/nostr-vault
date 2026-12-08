package com.nostrvault.data.model

import com.nostrvault.ui.navigation.NotificationNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A tapped notification lands on its line in Vault › Vault (Logen 2026-12-07). Mirrors iOS VaultActivityFocusTests (#3215). */
class VaultActivityFocusTest {
    private val me = "a".repeat(64)
    private val ann = "b".repeat(64)
    private val bob = "c".repeat(64)
    private val post = "1".repeat(64)
    private val like = "2".repeat(64)
    private val reply = "3".repeat(64)
    private val repost = "4".repeat(64)

    private fun event(
        id: String, pubkey: String, kind: Int = 1, at: Long,
        content: String = "", tags: List<List<String>> = emptyList(),
    ) = VaultActivity.Event(id, pubkey, kind, at, content, tags)

    private val lines: List<VaultActivity>
        get() = VaultActivity.build(
            events = listOf(
                event(post, me, at = 100, content = "mine"),
                event(like, ann, kind = 7, at = 110, content = "+", tags = listOf(listOf("e", post), listOf("p", me))),
                event(repost, bob, kind = 6, at = 115, tags = listOf(listOf("e", post), listOf("p", me))),
                event(reply, bob, at = 120, content = "hi", tags = listOf(listOf("e", post), listOf("p", me))),
            ),
            owner = me, noteKinds = setOf(1, 6), now = 1_000,
        )

    @Test fun `relay event types open the Vault line, others keep their routes`() {
        for (type in listOf("mention", "reply", "quote", "repost", "reaction", "zap")) {
            assertTrue(type, VaultActivityFocus.opensVaultLine(type))
        }
        for (type in listOf("dm", "giftwrap", "follow", "followers", "group", "")) {
            assertFalse(type, VaultActivityFocus.opensVaultLine(type))
        }
    }

    @Test fun `a reply lands on its own line`() {
        assertEquals(reply, VaultActivityFocus.lineId(lines, "reply", reply, emptyList()))
    }

    @Test fun `a like lands on the folded line for the post it liked`() {
        val id = VaultActivityFocus.lineId(lines, "reaction", like, listOf(post))
        assertEquals(VaultActivity.foldId(VaultActivity.Kind.REACTION, post), id)
        assertTrue(lines.any { it.id == id })
    }

    @Test fun `a repost lands on the repost line, not the like line`() {
        val id = VaultActivityFocus.lineId(lines, "repost", repost, listOf(post))
        assertEquals(VaultActivity.foldId(VaultActivity.Kind.REPOST, post), id)
    }

    @Test fun `no matching line falls back`() {
        val other = "9".repeat(64)
        assertNull(VaultActivityFocus.lineId(lines, "mention", other, emptyList()))
        assertNull(VaultActivityFocus.lineId(lines, "reaction", other, listOf(other)))
        // A like's target alone is not the reply line on that post.
        assertNull(VaultActivityFocus.lineId(lines, "zap", other, listOf(post)))
    }

    @Test fun `target and author come from the carried event`() {
        val json = """{"id":"$like","pubkey":"$ann","created_at":110,"kind":7,"tags":[["e","$post"],["p","$me"]],"content":"+","sig":""}"""
        val carried = NotificationNote.decode(json)!!
        assertEquals(post, VaultActivityFocus.targetId("reaction", null, carried.tags))
        assertEquals(ann, carried.pubkey)
        // The carried post wins over the tags.
        assertEquals(bob, VaultActivityFocus.targetId("reaction", bob, carried.tags))
        assertNull(VaultActivityFocus.targetId("reply", null, carried.tags))
        assertNull(VaultActivityFocus.targetId("reaction", null, null))
    }

    @Test fun `only the landed line is marked seen`() {
        val seen = setOf(reply)
        assertFalse(VaultActivityFocus.isUnread(120, 100, reply, seen))
        assertTrue(VaultActivityFocus.isUnread(110, 100, like, seen))
        assertFalse(VaultActivityFocus.isUnread(90, 100, like, seen))
    }
}
