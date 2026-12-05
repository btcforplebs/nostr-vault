package com.nostrvault.util

import com.nostrvault.ui.screens.dashboard.DashboardViewModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** V-D16: the zap receipt cache drops its least recently used entry, never the one just added. */
class BoundedLruCacheTest {
    @Test fun `the newest entry always stays`() {
        val c = BoundedLruCache<String, Int>(500)
        for (i in 0 until 2_000) {
            c["id$i"] = i
            assertNotNull("id$i dropped as it was added", c["id$i"])
        }
        assertEquals(500, c.size)
        assertNull(c["id0"])
        assertEquals(1_999, c["id1999"])
    }

    @Test fun `a read keeps an entry from being dropped`() {
        val c = BoundedLruCache<String, Int>(3)
        c["a"] = 1; c["b"] = 2; c["c"] = 3
        c["a"]
        c["d"] = 4
        assertNull(c["b"])
        assertEquals(1, c["a"])
    }

    @Test fun `every receipt the lists can hold fits`() {
        assertEquals(DashboardViewModel.MAX_ALL_EVENTS + DashboardViewModel.ALL_EVENTS_TRIM_SLACK, DashboardViewModel.MAX_ZAP_RECEIPT_CACHE)
    }
}
