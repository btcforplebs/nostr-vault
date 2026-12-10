package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** iOS OwnRelayListRefreshTests (#3451): only a list confirmed missing is "no relay list". */
class OwnRelayListRefreshTest {
    @Test fun aListWithWriteRelaysIsFound() {
        assertEquals(
            OwnRelayListRefresh.Found(listOf("wss://a.example", "wss://b.example")),
            OwnRelayListRefresh.outcome(listOf("wss://a.example", "wss://b.example", "wss://A.example/"), confirmedNone = false),
        )
    }

    @Test fun aListWithOnlyLoopbackOrNoWriteRelaysIsNone() {
        assertEquals(OwnRelayListRefresh.None, OwnRelayListRefresh.outcome(listOf("ws://127.0.0.1:4869"), confirmedNone = false))
        assertEquals(OwnRelayListRefresh.None, OwnRelayListRefresh.outcome(emptyList(), confirmedNone = false))
    }

    @Test fun noListAndEveryRelayAnsweredIsNone() {
        assertEquals(OwnRelayListRefresh.None, OwnRelayListRefresh.outcome(null, confirmedNone = true))
    }

    @Test fun noListAndNotEveryRelayAnsweredIsUnknown() {
        assertEquals(OwnRelayListRefresh.Unknown, OwnRelayListRefresh.outcome(null, confirmedNone = false))
    }

    @Test fun anOwnAccountMissingWriteRelaysIsFetchedAgain() {
        assertTrue(OwnRelayListRefresh.needsFetch(hasInbox = true, hasDM = true, hasOutbox = false) { true })
        assertFalse(OwnRelayListRefresh.needsFetch(hasInbox = true, hasDM = true, hasOutbox = false) { false })
        assertFalse(OwnRelayListRefresh.needsFetch(hasInbox = true, hasDM = true, hasOutbox = true) { true })
        assertTrue(OwnRelayListRefresh.needsFetch(hasInbox = false, hasDM = true, hasOutbox = true) { false })
        assertTrue(OwnRelayListRefresh.needsFetch(hasInbox = true, hasDM = false, hasOutbox = true) { false })
    }

    @Test fun retriesTwiceBeforeSayingNoneAnswered() {
        assertEquals(2, OwnRelayListRefresh.RETRY_DELAYS_MS.size)
        assertEquals("Couldn't follow: none of your relays answered, so your newest follow list can't be checked. " +
            "Nothing changed. Check your connection, then try again.",
            followFailedMessage(follow = true, FollowPublishFailure.NoneAnswered))
    }
}
