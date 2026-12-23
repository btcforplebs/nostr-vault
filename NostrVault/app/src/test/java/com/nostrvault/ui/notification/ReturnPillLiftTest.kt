package com.nostrvault.ui.notification

import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Test

/** How far the floating button rises for the return pill. */
class ReturnPillLiftTest {
    @Test fun theButtonStandsAGapClearOfThePill() {
        // Tip at 86, a 44 pill: its top is at 130, the button's bottom 8 above that.
        assertEquals(138.dp - 84.dp, ReturnPillLift.clear(tip = 86.dp, pill = 44.dp, row = 84.dp))
    }

    @Test fun noPillMeasuredYetLiftsNothing() {
        assertEquals(0.dp, ReturnPillLift.clear(tip = 86.dp, pill = 0.dp, row = 84.dp))
    }

    @Test fun aPillBelowTheRowNeverPullsTheButtonDown() {
        assertEquals(0.dp, ReturnPillLift.clear(tip = 10.dp, pill = 20.dp, row = 84.dp))
    }
}
