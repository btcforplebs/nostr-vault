package com.nostrvault.ui.screens

import com.nostrvault.service.BlossomBackupSummary
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

/**
 * V-D15: each pass builds a new badge state per tile; equal values must
 * compare equal (the actions are new lambdas each time), so a tile whose
 * answer did not change is skipped.
 */
class BackupBadgeStateEqualityTest {
    private fun state(busy: Boolean = false, summary: BlossomBackupSummary? = null, mirrors: Int = 2, local: Boolean = true) =
        BackupBadgeState(summary = summary, mirrorCount = mirrors, isLocal = local, busy = busy, onMirror = {}, onSaveToVault = {})

    @Test fun `the same answer is equal, whatever the action lambdas`() {
        assertEquals(state(), state())
        assertEquals(state().hashCode(), state().hashCode())
    }

    @Test fun `a changed answer is not equal`() {
        assertNotEquals(state(), state(busy = true))
        assertNotEquals(state(), state(mirrors = 3))
        assertNotEquals(state(), state(local = false))
        assertNotEquals(state(), state(summary = BlossomBackupSummary(present = 1, unreachable = 0, total = 2, missing = listOf("b"))))
    }
}
