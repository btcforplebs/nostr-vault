package com.nostrvault.ui.screens

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** NU7: "Next" before "I backed up my key" is ticked looked tappable (white label on grey). */
class WizardButtonLookTest {
    @Test
    fun disabledNextIsDimmedLikeIOS() {
        assertEquals(0.4f, WizardButtonLook.alpha(enabled = false, isLoading = false), 0.001f)
    }

    @Test
    fun enabledAndLoadingStayFull() {
        assertEquals(1f, WizardButtonLook.alpha(enabled = true, isLoading = false), 0.001f)
        // "Make My Key" passes enabled = !isLoading: its spinner must not fade.
        assertEquals(1f, WizardButtonLook.alpha(enabled = false, isLoading = true), 0.001f)
        assertTrue(WizardButtonLook.alpha(false, false) < WizardButtonLook.alpha(true, false))
    }
}
