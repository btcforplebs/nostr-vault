package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors iOS FeedOutboxPlanTests (#227). */
class FeedOutboxPlanTest {
    private val feed = listOf("wss://relay.primal.net", "wss://nostr-pub.wellorder.net")
    /** The fallback mechanism, tested with a relay of the test's own: the app passes the public three only when the user turned them on. */
    private val fallback = "wss://fallback.example"

    /** No hidden relay: a follow with no list is reached only through the owner's own relays. */
    @Test
    fun `no fallback relay by default`() {
        val plan = FeedOutboxPlan.plan(
            follows = listOf("a", "b"), writeRelays = mapOf("b" to listOf("wss://relay.damus.io")), feedRelays = feed,
        )
        assertEquals(mapOf("wss://relay.damus.io" to listOf("b")), plan)
        assertTrue(plan.keys.none { "ditto" in it })
    }

    /**
     * A follow who writes to a feed relay is already covered and costs no
     * extra socket; one who writes elsewhere gets that relay, asked only for them.
     */
    @Test
    fun `only follows the feed relays miss are asked elsewhere`() {
        val plan = FeedOutboxPlan.plan(
            follows = listOf("a", "b", "c"),
            writeRelays = mapOf("a" to listOf("wss://nostr-pub.wellorder.net/"), "b" to listOf("wss://relay.damus.io"), "c" to emptyList()),
            feedRelays = feed, fallbackRelays = listOf(fallback),
        )
        assertEquals(mapOf("wss://relay.damus.io" to listOf("b"), fallback to listOf("c")), plan)
    }

    /** Case and a trailing slash do not make a relay a different one. */
    @Test
    fun `feed relay match ignores case and trailing slash`() {
        val plan = FeedOutboxPlan.plan(
            follows = listOf("a"),
            writeRelays = mapOf("a" to listOf("WSS://Relay.Primal.NET/")),
            feedRelays = feed,
        )
        assertTrue(plan.isEmpty())
    }

    /**
     * The relay reaching the most follows still short of their two relays is
     * picked first, and no follow is asked on more than two.
     */
    @Test
    fun `greedy cover picks the widest relay and asks each follow at most twice`() {
        val plan = FeedOutboxPlan.plan(
            follows = listOf("a", "b", "c", "d"),
            writeRelays = mapOf(
                "a" to listOf("wss://relay.damus.io", "wss://x.example"),
                "b" to listOf("wss://relay.damus.io"),
                "c" to listOf("wss://relay.damus.io", "wss://y.example", "wss://z.example"),
                "d" to listOf("wss://y.example"),
            ),
            feedRelays = feed,
        )
        assertEquals(listOf("wss://relay.damus.io", "wss://y.example", "wss://x.example"), plan.keys.toList())
        assertEquals(listOf("a", "b", "c"), plan["wss://relay.damus.io"])
        assertEquals(listOf("c", "d"), plan["wss://y.example"])
        assertEquals(listOf("a"), plan["wss://x.example"])
        assertNull("c already has two", plan["wss://z.example"])
        val asked = plan.values.flatten().groupingBy { it }.eachCount()
        assertTrue(asked.values.all { it <= FeedOutboxPlan.RELAYS_PER_FOLLOW })
    }

    /** A feed relay the follow writes to is one of their two: only one more is asked. */
    @Test
    fun `a feed relay counts as one of the two`() {
        val lists = mapOf(
            "a" to listOf("wss://relay.primal.net", "wss://x.example", "wss://y.example"),
            "b" to listOf("wss://relay.primal.net", "wss://nostr-pub.wellorder.net", "wss://x.example"),
        )
        val plan = FeedOutboxPlan.plan(follows = listOf("a", "b"), writeRelays = lists, feedRelays = feed)
        assertEquals(mapOf("wss://x.example" to listOf("a")), plan)
    }

    /** The old rule, one relay each, is still there for a caller that wants it. */
    @Test
    fun `one relay per follow when asked for`() {
        val lists = mapOf("a" to listOf("wss://x.example", "wss://y.example"))
        val plan = FeedOutboxPlan.plan(follows = listOf("a"), writeRelays = lists, feedRelays = feed, perFollow = 1)
        assertEquals(mapOf("wss://x.example" to listOf("a")), plan)
    }

    @Test
    fun `extra relays are capped`() {
        assertEquals(20, FeedOutboxPlan.MAX_EXTRA_RELAYS)
        val lists = (0 until 30).associate { "p$it" to listOf("wss://r$it.example") }
        val plan = FeedOutboxPlan.plan(follows = lists.keys, writeRelays = lists, feedRelays = feed)
        assertEquals(FeedOutboxPlan.MAX_EXTRA_RELAYS, plan.size)
    }

    /** Private and unreachable relays are somebody else's setup. */
    @Test
    fun `unreachable relays are never picked`() {
        val lists = mapOf(
            "a" to listOf(
                "ws://plain.example", "wss://abc.onion", "wss://127.0.0.1:7777",
                "wss://192.168.1.4", "wss://localhost", "wss://box.local",
            ),
        )
        val plan = FeedOutboxPlan.plan(follows = listOf("a"), writeRelays = lists, feedRelays = feed, fallbackRelays = listOf(fallback))
        assertEquals("no usable relay = no list", mapOf(fallback to listOf("a")), plan)
    }

    /**
     * nos.lol and nostr.mom were down on 2026-10-04 while feed relays (both
     * left the defaults on 2026-10-12); a follow reached only through one of
     * them was not reached at all.
     */
    @Test
    fun `a down feed relay reaches nobody`() {
        val lists = mapOf("a" to listOf("wss://nostr-pub.wellorder.net", "wss://relay.damus.io"))
        assertTrue(FeedOutboxPlan.plan(follows = listOf("a"), writeRelays = lists, feedRelays = feed, perFollow = 1).isEmpty())
        val plan = FeedOutboxPlan.plan(
            follows = listOf("a"), writeRelays = lists, feedRelays = feed,
            unreachableRelays = listOf("wss://nostr-pub.wellorder.net/"), perFollow = 1,
        )
        assertEquals(mapOf("wss://relay.damus.io" to listOf("a")), plan)
        val onlyDown = FeedOutboxPlan.plan(
            follows = listOf("b"), writeRelays = mapOf("b" to listOf("wss://relay.damus.io")),
            feedRelays = feed, unreachableRelays = listOf("wss://relay.damus.io"), fallbackRelays = listOf(fallback),
        )
        assertEquals("never pick a down relay", mapOf(fallback to listOf("b")), onlyDown)
    }

    /**
     * Follows with no relay list go to the fallback, which also takes any
     * listed follow it reaches — so they are not asked twice.
     */
    @Test
    fun `unlisted follows go to the fallback once`() {
        val plan = FeedOutboxPlan.plan(
            follows = listOf("a", "b", "c"),
            writeRelays = mapOf("b" to listOf(fallback, "wss://relay.damus.io"), "c" to listOf("wss://relay.damus.io")),
            feedRelays = feed, fallbackRelays = listOf(fallback),
        )
        assertEquals(listOf("a", "b"), plan[fallback])
        assertEquals("b has one more to go, c two", listOf("b", "c"), plan["wss://relay.damus.io"])
        assertTrue(
            "a fallback already among the feed relays costs nothing",
            FeedOutboxPlan.plan(follows = listOf("a"), writeRelays = emptyMap(), feedRelays = feed + fallback, fallbackRelays = listOf(fallback)).isEmpty(),
        )
        assertTrue(
            FeedOutboxPlan.plan(follows = listOf("a"), writeRelays = emptyMap(), feedRelays = feed, fallbackRelays = emptyList()).isEmpty(),
        )
    }

    @Test
    fun `the fallback counts toward the cap`() {
        val lists = (0 until 30).associate { "p$it" to listOf("wss://r$it.example") }
        val plan = FeedOutboxPlan.plan(follows = lists.keys + "unlisted", writeRelays = lists, feedRelays = feed, fallbackRelays = listOf(fallback))
        assertEquals(FeedOutboxPlan.MAX_EXTRA_RELAYS, plan.size)
        assertEquals(listOf("unlisted"), plan[fallback])
    }

    /** The public three, each asked for the follows with no list, skipping one the feed already asks. */
    @Test
    fun `public fallbacks each take the unlisted follows`() {
        val plan = FeedOutboxPlan.plan(
            follows = listOf("a", "b"), writeRelays = mapOf("b" to listOf("wss://x.example")),
            feedRelays = feed, fallbackRelays = FeedOutboxPlan.PUBLIC_FALLBACK_RELAYS,
        )
        assertEquals(
            mapOf(
                "wss://relay.snort.social" to listOf("a"),
                "wss://relay.btcforplebs.com" to listOf("a"),
                "wss://x.example" to listOf("b"),
            ),
            plan,
        )
    }

    @Test
    fun `unlisted means no usable write relay`() {
        val lists = mapOf("b" to listOf("wss://x.example"), "c" to listOf("ws://plain.example"), "d" to emptyList())
        assertEquals(listOf("a", "c", "d"), FeedOutboxPlan.unlisted(listOf("a", "b", "c", "d"), lists))
    }

    /** Same inputs, same relays: map order must not change the pick. */
    @Test
    fun `ties are broken the same way every time`() {
        val lists = mapOf("a" to listOf("wss://b.example"), "b" to listOf("wss://a.example"))
        repeat(20) {
            val plan = FeedOutboxPlan.plan(follows = listOf("a", "b"), writeRelays = lists, feedRelays = feed, maxExtraRelays = 1)
            assertEquals(listOf("wss://a.example"), plan.keys.toList())
        }
    }

    /** The feed keeps the last plan while these are equal, so they must say when anything changed. */
    @Test
    fun `inputs are equal only when nothing that shapes the plan changed`() {
        val a = FeedOutboxPlan.Inputs(listOf("p1", "p2"), mapOf("p1" to listOf("wss://a")), feed, emptySet())
        assertEquals(a, a.copy(follows = listOf("p1", "p2"), writeRelays = mapOf("p1" to listOf("wss://a"))))
        assertNotEquals(a, a.copy(follows = listOf("p1")))
        assertNotEquals(a, a.copy(writeRelays = mapOf("p1" to listOf("wss://b"))))
        assertNotEquals(a, a.copy(feedRelays = feed.take(1)))
        assertNotEquals(a, a.copy(unreachableRelays = setOf("wss://a")))
        assertNotEquals(a, a.copy(fallbackRelays = FeedOutboxPlan.PUBLIC_FALLBACK_RELAYS))
    }

    @Test
    fun `a plan from inputs is the plan from the same values`() {
        val writes = mapOf("p1" to listOf("wss://a"), "p2" to listOf("wss://b"))
        val inputs = FeedOutboxPlan.Inputs(listOf("p1", "p2", "p3"), writes, feed, setOf("wss://b"))
        assertEquals(
            FeedOutboxPlan.plan(listOf("p1", "p2", "p3"), writes, feed, listOf("wss://b")),
            FeedOutboxPlan.plan(inputs),
        )
    }
}
