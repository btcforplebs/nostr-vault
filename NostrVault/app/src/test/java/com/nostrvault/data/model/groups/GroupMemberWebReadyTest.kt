package com.nostrvault.data.model.groups

import com.nostrvault.data.model.groups.GroupMemberWebCheck.webReady
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The join warning waits for the open account's web (iOS #3277). */
class GroupMemberWebReadyTest {
    private val me = "a".repeat(64)
    private val old = "b".repeat(64)

    @Test fun waitsForTheFollowList() {
        assertFalse(webReady(me, followsKnown = false, follows = 0, savedGraph = 0, webOwner = null, webFollows = null))
        assertFalse(webReady(me, followsKnown = false, follows = 200, savedGraph = 5000, webOwner = me, webFollows = 200))
    }

    @Test fun withFollowsWaitsForThisAccountsWebAtItsFollowCount() {
        // Web still loading.
        assertFalse(webReady(me, true, 200, savedGraph = 0, webOwner = null, webFollows = null))
        // Right after a switch: the old account's web.
        assertFalse(webReady(me, true, 200, savedGraph = 5000, webOwner = old, webFollows = 200))
        // Counted before the follows came in.
        assertFalse(webReady(me, true, 200, savedGraph = 40, webOwner = me, webFollows = 0))
        assertTrue(webReady(me, true, 200, savedGraph = 5000, webOwner = me, webFollows = 200))
    }

    @Test fun noFollowsIsReadyOnceKnown() {
        assertTrue(webReady(me, true, 0, savedGraph = 0, webOwner = null, webFollows = null))
    }

    @Test fun signedOutIsNeverReady() {
        assertFalse(webReady("", true, 0, 0, null, null))
    }
}
