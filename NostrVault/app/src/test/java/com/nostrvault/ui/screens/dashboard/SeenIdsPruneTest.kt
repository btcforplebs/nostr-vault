package com.nostrvault.ui.screens.dashboard

import org.junit.Assert.assertEquals
import org.junit.Test

/** V-D16: holding 10 000+ events, the seen-id set is cut once per 1 000 new ids, not on every event. */
class SeenIdsPruneTest {
    private val max = DashboardViewModel.MAX_SEEN_IDS

    @Test fun `a cut that leaves the set small keeps the plain limit`() {
        assertEquals(max, SeenIdsPrune.nextLimit(keptAfter = 4_000, max = max))
    }

    @Test fun `a cut that leaves it at the cap waits a tenth more before the next`() {
        assertEquals(11_200, SeenIdsPrune.nextLimit(keptAfter = 10_200, max = max))
    }

    @Test fun `with the vault full, a thousand events make one cut, not a thousand`() {
        var limit = max
        var size = 10_201 // allEvents holds 10 000 + 200 slack, all seen
        var cuts = 0
        repeat(1_000) {
            size++
            if (size > limit) {
                cuts++
                size = 10_201 // the cut keeps what is held
                limit = SeenIdsPrune.nextLimit(size, max)
            }
        }
        assertEquals(1, cuts)
    }
}
