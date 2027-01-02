package com.nostrvault.service

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** When a failed follow edit's rollback sends the feed REQ again (#4557, Tod's two cases). */
class FollowRollbackResendTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)
    private val c = "c".repeat(64)
    private val r1 = "wss://one"
    private val r2 = "wss://two"

    @Test fun aFailedFollowSendsNothing() {
        // Followed {b, c}; the tap on a re-sent with a; the save failed, {b, c} comes back.
        val sent = mapOf(r1 to setOf(a, b, c), r2 to setOf(a, b, c))
        assertFalse(FollowRollbackResend.needed(listOf(b, c), sent, listOf(r1, r2)))
    }

    @Test fun aFailedUnfollowWithNoSendSinceSendsNothing() {
        // The unfollow tap of b sends nothing, so every REQ still holds b.
        assertFalse(FollowRollbackResend.needed(listOf(b, c), mapOf(r1 to setOf(b, c)), listOf(r1)))
    }

    @Test fun aRelayThatReconnectedWithoutTheUnfollowedOneResends() {
        // Unfollowed b; r2 reconnected while the save waited and was sent {c}; the save failed, b comes back.
        val sent = mapOf(r1 to setOf(b, c), r2 to setOf(c))
        assertTrue(FollowRollbackResend.needed(listOf(b, c), sent, listOf(r1, r2)))
    }

    @Test fun aLaterTapsResendWithoutTheUnfollowedOneResends() {
        // Unfollowed b, then followed a, which re-sent {a, c}; both refused, the last real list {b, c} comes back.
        val sent = mapOf(r1 to setOf(a, c))
        assertTrue(FollowRollbackResend.needed(listOf(b, c), sent, listOf(r1)))
    }

    @Test fun onlyConnectedRelaysCount() {
        // r2 is down: it sends the current list when it reconnects.
        val sent = mapOf(r1 to setOf(b, c), r2 to setOf(c))
        assertFalse(FollowRollbackResend.needed(listOf(b, c), sent, listOf(r1)))
        // A connected relay never sent a feed REQ sends the current list when it does.
        assertFalse(FollowRollbackResend.needed(listOf(b, c), emptyMap(), listOf(r1)))
    }
}
