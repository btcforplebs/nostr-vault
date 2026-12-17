package com.nostrvault.service.emoji

import com.nostrvault.service.NostrEvent
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class EmojiListChainTest {
    private val me = "a".repeat(64)

    private fun list(at: Long, vararg sets: String, by: String = me) =
        NostrEvent("id$at-${sets.joinToString()}", by, at, 10030, sets.map { listOf("a", it) }, "", "")

    /** A change as EmojiListSave makes it: read the base, wait on the network, save base + one set a second later. */
    private suspend fun add(chain: EmojiListChain, relays: NostrEvent, set: String): NostrEvent =
        chain.run(me, relays) { shown ->
            val base = shown!!
            delay(50)
            val next = list(base.createdAt + 1, *(base.tags.map { it[1] } + set).toTypedArray())
            next to next
        }

    @Test
    fun twoQuickAddsBothLand() = runTest {
        val chain = EmojiListChain()
        // The relays still serve the old list for both: the second Add must build on the first one's save.
        val old = list(100, "30030:x:a")
        listOf("30030:x:b", "30030:x:c").map { async { add(chain, old, it) } }.awaitAll()
        assertEquals(listOf("30030:x:a", "30030:x:b", "30030:x:c"), chain.held(me)!!.tags.map { it[1] }.sorted())
    }

    @Test
    fun aNewerListOnScreenWins() = runTest {
        val chain = EmojiListChain()
        chain.run(me, null) { Unit to list(100, "s1") }
        var seen: NostrEvent? = null
        chain.run(me, list(200, "other-client")) { seen = it; Unit to null }
        assertEquals(200L, seen!!.createdAt)
    }

    @Test
    fun anotherAccountsListIsNotTheBase() = runTest {
        val chain = EmojiListChain()
        var seen: NostrEvent? = list(1, "x")
        chain.run(me, list(100, "s", by = "b".repeat(64))) { seen = it; Unit to null }
        assertNull(seen)
    }
}
