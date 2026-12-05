package com.nostrvault.ui.screens

import com.nostrvault.ui.screens.VaultPaging.Step
import org.junit.Assert.assertEquals
import org.junit.Test

class VaultPagingTest {
    @Test fun `rows held past the cap show first`() {
        assertEquals(Step.SHOW_MORE, VaultPaging.step(shown = 100, available = 180, noOlder = false, loading = false))
    }

    // V-D7: 30 mentions among 800 held lines; the cap is already past them.
    @Test fun `a filtered list with every match shown pages older`() {
        assertEquals(Step.PAGE_OLDER, VaultPaging.step(shown = 100, available = 30, noOlder = false, loading = false))
    }

    // V-D5: a short list, everything held already shown.
    @Test fun `a short list pages older`() {
        assertEquals(Step.PAGE_OLDER, VaultPaging.step(shown = 100, available = 12, noOlder = false, loading = false))
    }

    @Test fun `nothing older or a page already running does nothing`() {
        assertEquals(Step.NONE, VaultPaging.step(shown = 100, available = 30, noOlder = true, loading = false))
        assertEquals(Step.NONE, VaultPaging.step(shown = 100, available = 30, noOlder = false, loading = true))
    }
}
