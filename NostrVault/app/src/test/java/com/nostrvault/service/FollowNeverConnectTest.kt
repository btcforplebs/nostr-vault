package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Relays review 11-28, low note: a relay the follow-list check needs that is on Never connect (purplepag.es for a
 * one-relay list, or an own relay) never answers. It isn't asked, still counts against the list as before (Tom/Tron,
 * PR 2611), and the refusal names it instead of giving no reason.
 */
class FollowNeverConnectTest {
    private val blocked = setOf("wss://purplepag.es", "wss://d.example.com")
    private val isBlocked: (String) -> Boolean = { ListMerge.key(it) in blocked.map(ListMerge::key) }

    private fun lookup(answered: Set<String>, reached: Set<String>, found: Boolean = false) = NostrService.ReplaceableLookup(
        if (found) NostrEvent(id = "f".repeat(64), pubkey = "a".repeat(64), createdAt = 100, kind = 3, tags = emptyList(), content = "", sig = "") else null,
        asked = reached.size, answered = answered.size, answeredBy = answered, reachedBy = reached,
    )

    @Test
    fun `one own relay with purplepag es on Never connect is not asked and the refusal names it`() {
        val own = listOf("wss://mine.example.com")
        assertEquals(own, FollowListKnown.askAlso(own, isBlocked))
        val failure = FollowPublishFailure.notKnown(own, setOf("wss://mine.example.com"), isBlocked)
        assertEquals(FollowPublishFailure.OnNeverConnect(listOf("purplepag.es")), failure)
        val pill = followFailedMessage(follow = true, failure = failure)
        assertTrue(pill, pill.startsWith("Couldn't follow: purplepag.es is on your Never Connect list"))
    }

    @Test
    fun `an own relay on Never connect is named when every other relay answered`() {
        val own = listOf("wss://a.example.com", "wss://b.example.com", "wss://d.example.com")
        assertEquals(own.dropLast(1), FollowListKnown.askAlso(own, isBlocked))
        val answered = setOf("wss://a.example.com", "wss://b.example.com")
        // No list found: every own relay must answer, and d never will.
        assertEquals(ListMerge.NOT_ANSWERED, FollowListKnown.unknownWhy(own, lookup(answered, answered), found = false, blocked = isBlocked))
        assertEquals(FollowPublishFailure.OnNeverConnect(listOf("d.example.com")), FollowPublishFailure.notKnown(own, answered, isBlocked))
    }

    @Test
    fun `a relay left out of the ask still counts against the list, as when it was asked`() {
        val own = listOf("wss://a.example.com", "wss://b.example.com", "wss://c.example.com", "wss://d.example.com")
        val answered = setOf("wss://a.example.com", "wss://b.example.com")
        // c timed out (not down); d is on Never connect and wasn't asked. 2 of 4 is not more than half.
        val l = lookup(answered, answered + "wss://c.example.com", found = true)
        assertEquals(ListMerge.NOT_ANSWERED, FollowListKnown.unknownWhy(own, l, found = true, blocked = isBlocked))
    }

    @Test
    fun `other relays still missing keep the usual reason`() {
        val own = listOf("wss://a.example.com", "wss://b.example.com", "wss://d.example.com")
        assertEquals(FollowPublishFailure.OneAnswered, FollowPublishFailure.notKnown(own, setOf("wss://a.example.com"), isBlocked))
        assertEquals(FollowPublishFailure.NoneAnswered, FollowPublishFailure.notKnown(own, emptySet(), { false }))
    }
}
