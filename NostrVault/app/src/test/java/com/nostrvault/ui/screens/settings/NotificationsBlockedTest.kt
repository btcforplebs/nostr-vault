package com.nostrvault.ui.screens.settings

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationsBlockedTest {
    @Test fun onlyOnButNotAllowedIsBlocked() {
        assertTrue(notificationsBlocked(on = true, allowedByAndroid = false))
        assertFalse(notificationsBlocked(on = true, allowedByAndroid = true))
        assertFalse(notificationsBlocked(on = false, allowedByAndroid = false))
    }
}
