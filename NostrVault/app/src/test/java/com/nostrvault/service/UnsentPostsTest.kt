package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The person is told about a post the relay gave up on after 7 days, and never about one that may have gone out. */
class UnsentPostsTest {
    private val week = UnsentPosts.KEPT_SECONDS
    private val hour = 3600L

    private fun waiting(id: String = "a", kind: Int = 1, queued: Long = 0, next: Long = 0, content: String = "hello") =
        UnsentPosts.parse("""[{"event":{"id":"$id","pubkey":"p","kind":$kind,"content":"$content","tags":[]},"queued_at":$queued,"attempts":9,"next_at":$next}]""")!!.single()

    private fun ids(before: List<UnsentPosts.Waiting>, now: List<UnsentPosts.Waiting>, at: Long) = UnsentPosts.givenUp(before, now, at).map { it.id }

    @Test fun `still listed past its 7 days is given up`() {
        assertEquals(emptyList<String>(), ids(emptyList(), listOf(waiting()), week))
        assertEquals(listOf("a"), ids(emptyList(), listOf(waiting()), week + 1))
    }

    @Test fun `gone with no try due before the end is given up`() =
        assertEquals(listOf("a"), ids(listOf(waiting(next = week + hour)), emptyList(), week + 60))

    @Test fun `gone after a try that may have worked says nothing`() {
        assertEquals(emptyList<String>(), ids(listOf(waiting(next = week - hour)), emptyList(), week + 60))
        assertEquals("sent on day 2", emptyList<String>(), ids(listOf(waiting(next = week + hour)), emptyList(), 2 * 24 * hour))
    }

    @Test fun `lists, reactions and reposts are not posts`() {
        for (kind in listOf(0, 3, 5, 6, 7, 10002)) assertEquals(emptyList<String>(), ids(emptyList(), listOf(waiting(kind = kind)), week + 1))
    }

    @Test fun `it looks often only near a post's end, and right after it`() {
        assertEquals(3_600_000L, UnsentPosts.nextLookMs(emptyList(), 0))
        assertEquals(3_600_000L, UnsentPosts.nextLookMs(listOf(waiting()), 0))
        assertEquals(600_000L, UnsentPosts.nextLookMs(listOf(waiting()), week - 2 * hour))
        assertEquals(31_000L, UnsentPosts.nextLookMs(listOf(waiting()), week - 30))
    }

    @Test fun `the message names the post`() {
        assertTrue(UnsentPosts.message(listOf(waiting(content = "good morning"))).contains("“good morning”"))
        assertTrue(waiting(content = "x".repeat(200)).label.length < 70)
        assertTrue(UnsentPosts.message(List(5) { waiting(id = "$it") }).contains("and 2 more"))
    }

    @Test fun `an empty queue and a half-written file are read safely`() {
        assertEquals(emptyList<UnsentPosts.Waiting>(), UnsentPosts.parse("null"))
        assertNull(UnsentPosts.parse("[{"))
    }
}
