package com.nostrvault.service

import android.content.Intent
import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Android keeps the share that opened the app and hands it over again when it rebuilds the app or opens it from
 * Recents: the photo was uploaded a second time, even if deleted since (Android hunt 2026-12-22, bug 14).
 */
class ShareHandledOnceTest {
    @Test fun `a share is handled when it opens the app`() {
        assertTrue(isFirstDelivery(restored = false, intentFlags = 0))
        assertTrue(isFirstDelivery(restored = false, intentFlags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION))
    }

    @Test fun `not again when Android rebuilds the app`() {
        assertFalse(isFirstDelivery(restored = true, intentFlags = 0))
    }

    @Test fun `not again from Recents`() {
        assertFalse(isFirstDelivery(restored = false, intentFlags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY))
    }

    /** Source-level because the activity needs a device: the launch asks first, a share to the open app always counts. */
    @Test fun `the launch asks before handling a share`() {
        val src = File("src/main/java/com/nostrvault/MainActivity.kt").readText()
        val create = src.substringAfter("override fun onCreate(").substringBefore("override fun onNewIntent(")
        assertTrue(create.contains("isFirstDelivery(restored = savedInstanceState != null, intent?.flags ?: 0)) handleShareIntent(intent)"))
        assertTrue(create.split("handleShareIntent(").size == 2)
        assertTrue(src.substringAfter("override fun onNewIntent(").substringBefore("\n    }").contains("handleShareIntent(intent)"))
    }
}
