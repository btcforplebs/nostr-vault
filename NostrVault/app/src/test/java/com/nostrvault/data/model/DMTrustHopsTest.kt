package com.nostrvault.data.model

import com.nostrvault.ui.screens.settings.MessageRequestsWords
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Message requests setting: who is within N hops ([DMTrust.trustedWithin]). Made-up keys. */
class DMTrustHopsTest {
    private val follow = "1".repeat(64)
    private val hop2 = "2".repeat(64)
    private val hop3 = "3".repeat(64)
    private val hop5 = "5".repeat(64)
    private val stranger = "9".repeat(64)

    private val follows = setOf(follow)
    /** The relay's web: your follows and the people they follow. */
    private val web = setOf(follow, hop2)
    private val rank = TrustRankCopy(
        account = "a".repeat(64), builtAt = 1_795_300_000, maxHop = 5, viewBar = 55.0, floor = 45.0,
        people = mapOf(
            follow to TrustRankCopy.Person(90.0, 1),
            hop2 to TrustRankCopy.Person(70.0, 2),
            hop3 to TrustRankCopy.Person(60.0, 3),
            hop5 to TrustRankCopy.Person(50.0, 5),
        ),
    )

    @Test
    fun oneHopIsOnlyYourFollows() {
        assertEquals(follows, DMTrust.trustedWithin(1, follows, web, rank))
    }

    @Test
    fun twoHopsIsTheRelayWeb() {
        assertEquals(web, DMTrust.trustedWithin(2, follows, web, rank))
    }

    @Test
    fun threeToFiveAddTheRankRings() {
        val three = DMTrust.trustedWithin(3, follows, web, rank)
        assertTrue(hop3 in three)
        assertFalse(hop5 in three)
        val five = DMTrust.trustedWithin(5, follows, web, rank)
        assertTrue(hop3 in five && hop5 in five && hop2 in five)
        assertFalse(stranger in five)
    }

    @Test
    fun withNoRankFileThreeToFiveActAsTwo() {
        assertEquals(web, DMTrust.trustedWithin(5, follows, web, null))
        assertEquals(2, DMTrust.hopsInUse(4, hasRank = false))
        assertEquals(4, DMTrust.hopsInUse(4, hasRank = true))
    }

    @Test
    fun outOfRangeIsHeldToOneToFive() {
        assertEquals(1, DMTrust.hopsInUse(0, hasRank = true))
        assertEquals(5, DMTrust.hopsInUse(9, hasRank = true))
        assertEquals(DMTrust.DEFAULT_HOPS, com.nostrvault.relay.HavenConfig().dmTrustHops)
    }

    @Test
    fun theRowSaysWhenHopsThreeToFiveWaitForTheDesktop() {
        assertTrue(MessageRequestsWords.caption(4, hasRank = false).contains("counts as 2 hops"))
        assertFalse(MessageRequestsWords.caption(4, hasRank = true).contains("counts as 2 hops"))
        assertTrue(MessageRequestsWords.caption(1, hasRank = false).contains("the people you follow reach"))
    }
}
