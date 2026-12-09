package com.nostrvault.fips.nearby

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The NSD lane's follow caps (Tron N2): a flood of adverts can't pile up callbacks or the resolve queue. */
class NsdFollowsTest {
    @Test fun `the caps are about 32`() {
        assertEquals(32, NsdFollows.MAX_FOLLOWED)
        assertEquals(32, NsdFollows.MAX_QUEUED)
    }

    @Test fun `a flood of live callbacks stops at the cap, and a freed place takes the next one`() {
        val f = NsdFollows<String>()
        val taken = (1..500).count { f.follow("svc$it", Any()) }
        assertEquals(32, taken)
        assertEquals(32, f.followedCount)
        assertFalse("a skipped one is not followed", f.isFollowed("svc33"))
        assertFalse("the same name twice is one", f.follow("svc1", Any()))
        f.remove("svc1")
        assertTrue(f.follow("svc33", Any()))
        assertFalse(f.follow("svc34", Any()))
    }

    @Test fun `a flood of resolves stops at the queue cap, and draining frees it`() {
        val f = NsdFollows<String>(maxFollowed = 100, maxQueued = 32)
        val queued = (1..500).count { f.enqueue("svc$it", "svc$it") }
        assertEquals(32, queued)
        assertEquals(32, f.queuedCount)
        assertFalse("skipped ones are not followed either", f.isFollowed("svc40"))
        assertEquals("svc1", f.nextQueued())
        assertTrue("still followed while it resolves", f.isFollowed("svc1"))
        assertTrue(f.enqueue("svc40", "svc40"))
        assertFalse(f.enqueue("svc41", "svc41"))
    }

    @Test fun `queued ones count toward the followed cap too`() {
        val f = NsdFollows<String>(maxFollowed = 3, maxQueued = 32)
        assertTrue(f.follow("a", Any()))
        assertTrue(f.enqueue("b", "b"))
        assertTrue(f.enqueue("c", "c"))
        assertFalse(f.enqueue("d", "d"))
        assertEquals(2, f.queuedCount)
    }

    @Test fun `clear empties both, and tokens are the callbacks held`() {
        val f = NsdFollows<String>()
        val cb = Any()
        f.follow("a", cb)
        f.enqueue("b", "b")
        assertEquals(setOf(cb, Unit), f.tokens().toSet())
        f.clear()
        assertEquals(0, f.followedCount)
        assertNull(f.nextQueued())
    }
}
