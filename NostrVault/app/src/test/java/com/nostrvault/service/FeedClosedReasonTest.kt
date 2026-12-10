package com.nostrvault.service

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FeedClosedReasonTest {
    @Test
    fun refusalsMarkTheRelayDown() {
        assertTrue(FeedClosedReason.isRefusal("kind not allowed: 1"))
        assertTrue(FeedClosedReason.isRefusal("blocked: not on the allow list"))
        assertTrue(FeedClosedReason.isRefusal("restricted: paid relay"))
        assertTrue(FeedClosedReason.isRefusal("invalid: too many authors"))
        assertTrue(FeedClosedReason.isRefusal("unsupported: filter"))
        assertTrue(FeedClosedReason.isRefusal("Reading Not Allowed"))
    }

    @Test
    fun passingTroubleDoesNot() {
        assertFalse(FeedClosedReason.isRefusal("rate-limited: slow down"))
        assertFalse(FeedClosedReason.isRefusal("error: too many filters"))
        assertFalse(FeedClosedReason.isRefusal("error: shutting down"))
        assertFalse(FeedClosedReason.isRefusal("auth-required: sign in"))
        assertFalse(FeedClosedReason.isRefusal(""))
    }
}
