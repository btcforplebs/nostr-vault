package com.nostrvault.ui.screens.profile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FollowerLabelTest {
    @Test fun ownLedgerIsExactAndShowsTotal() {
        val l = FollowerLabel.of(inWeb = 494, exact = true, seen = 0, total = 1_500)
        assertFalse(l.partial)
        assertEquals("494", followerValue(l))
        assertEquals("in your web · 1.5k total", followerSuffix(l))
    }

    @Test fun unknownTotalIsHidden() {
        val l = FollowerLabel.of(inWeb = 494, exact = true, seen = 0, total = null)
        assertNull(l.total)
        assertEquals("in your web", followerSuffix(l))
    }

    @Test fun sampleBelowTotalKeepsPlus() {
        val l = FollowerLabel.of(inWeb = 48, exact = false, seen = 100, total = 1_250)
        assertTrue(l.partial)
        assertEquals("48+", followerValue(l))
    }

    @Test fun sampleWithUnknownTotalKeepsPlus() {
        assertEquals("48+", followerValue(FollowerLabel.of(48, exact = false, seen = 60, total = null)))
    }

    @Test fun everyFollowerSeenDropsPlus() {
        val l = FollowerLabel.of(inWeb = 12, exact = false, seen = 20, total = 20)
        assertFalse(l.partial)
        assertEquals("12", followerValue(l))
    }

    @Test fun totalNeverBelowWhatWasSeen() {
        // A relay COUNT can lag the sample; M is at least what was seen.
        assertEquals(130, FollowerLabel.of(40, exact = false, seen = 130, total = 90).total)
        assertEquals(500, FollowerLabel.of(500, exact = true, seen = 0, total = 300).total)
    }

    @Test fun unknownAndZero() {
        assertEquals("—", followerValue(FollowerLabel()))
        assertEquals("0", followerValue(FollowerLabel.of(0, exact = false, seen = 5, total = 900)))
    }

    @Test fun whyLineMatchesAppleAndWeb() {
        assertEquals("Only people in your web of trust are counted, so bots and spam are left out.", FollowerLabel.WHY)
    }
}
