package com.nostrvault.ui.screens.wallet

import org.junit.Assert.assertEquals
import org.junit.Test

class WalletBalanceAgeTest {
    @Test fun `ages read plainly`() {
        val now = 10L * 24 * 60 * 60_000
        assertEquals("just now", balanceAge(now - 30_000, now))
        assertEquals("5 min ago", balanceAge(now - 5 * 60_000, now))
        assertEquals("2 h ago", balanceAge(now - 2 * 60 * 60_000, now))
        assertEquals("3 days ago", balanceAge(now - 3L * 24 * 60 * 60_000, now))
    }
}
