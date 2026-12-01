package com.nostrvault.service.calls

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CallPermissionsTest {
    @Test fun `voice asks for the microphone only, video adds the camera`() {
        assertEquals(listOf("android.permission.RECORD_AUDIO"), CallPermissions.needed(CallType.VOICE))
        assertEquals(listOf("android.permission.RECORD_AUDIO", "android.permission.CAMERA"), CallPermissions.needed(CallType.VIDEO))
    }

    @Test fun `no microphone no call, no camera still calls`() {
        assertFalse(CallPermissions.canCall { false })
        assertTrue(CallPermissions.canCall { it == "android.permission.RECORD_AUDIO" })
    }

    @Test fun `ringing stays off until the call screens land`() {
        assertFalse(CallFeature.RINGS)
    }
}
