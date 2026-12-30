package com.nostrvault.service

import com.nostrvault.service.deleted.DeletedPost
import com.nostrvault.service.deleted.DeletedPostsStore
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** "No relay took it" can also mean the answer got lost, so another un-delete must never make a second post. */
class UndeleteAgainTest {
    @get:Rule val tmp = TemporaryFolder()
    private val me = "a".repeat(64)

    @Test fun `trying an un-delete again sends the same signed post`() = runTest {
        val store = DeletedPostsStore(tmp.newFolder())
        val post = DeletedPost("7".repeat(64), me, 1_700_000_000L, 1, emptyList(), "hello", "f".repeat(128), System.currentTimeMillis())
        store.save(post)
        var signed = 0
        val sent = mutableListOf<String>()
        var answer = BroadcastTally.Outcome.REFUSED
        val nostr = mockk<NostrService>(relaxed = true) {
            every { activeHexPubkey } returns me
            coEvery { signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } answers {
                NostrEvent("${++signed}".padStart(64, '0'), me, 1_800_000_000L + signed, 1, emptyList(), "hello", "f".repeat(128))
            }
            every { postEvent(any(), any()) } answers {
                sent += firstArg<NostrEvent>().id
                secondArg<(BroadcastTally.Outcome) -> Unit>()(answer)
            }
        }
        assertFalse(nostr.undelete(post, store, mockk(relaxed = true)))
        assertEquals("the copy is kept", listOf(post), store.posts(me))
        answer = BroadcastTally.Outcome.ACCEPTED
        assertTrue(nostr.undelete(post, store, mockk(relaxed = true)))
        assertEquals("one post, sent twice", 1, sent.distinct().size)
        assertEquals(2, sent.size)
        assertEquals(emptyList<DeletedPost>(), store.posts(me))
    }

    /** Un-delete sends to every relay: a post for picked relays only stays deleted, its copy kept. */
    @Test fun `a post for picked relays only is not posted everywhere`() = runTest {
        val store = DeletedPostsStore(tmp.newFolder())
        val tags = com.nostrvault.data.model.PickedOnlyMark.tags(emptyList())
        val post = DeletedPost("7".repeat(64), me, 1_700_000_000L, 1, tags, "hello", "f".repeat(128), System.currentTimeMillis())
        store.save(post)
        val nostr = mockk<NostrService>(relaxed = true) { every { activeHexPubkey } returns me }
        assertFalse(nostr.undelete(post, store, mockk(relaxed = true)))
        io.mockk.verify(exactly = 0) { nostr.postEvent(any(), any()) }
        assertEquals(listOf(post), store.posts(me))
    }
}
