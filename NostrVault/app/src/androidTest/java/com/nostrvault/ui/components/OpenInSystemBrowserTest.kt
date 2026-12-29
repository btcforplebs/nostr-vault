package com.nostrvault.ui.components

import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** "Open in Default Browser" goes to a browser: not to a list of every app, not back to this one, and never for `.fips`. */
@RunWith(AndroidJUnit4::class)
class OpenInSystemBrowserTest {
    private val app: Context = InstrumentationRegistry.getInstrumentation().targetContext

    private fun started(url: String): List<Intent> {
        val out = mutableListOf<Intent>()
        NostrWebLinks.openInSystemBrowser(object : ContextWrapper(app) {
            override fun startActivity(intent: Intent) { out += intent }
        }, url)
        return out
    }

    private fun takers(intent: Intent) =
        app.packageManager.queryIntentActivities(intent, PackageManager.MATCH_ALL).map { it.activityInfo.packageName }

    @Test fun aNostrWebLinkNeverComesBackHere() {
        val link = "https://nostrvault.app/p/npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
        assertTrue("this app does claim the link", app.packageName in takers(Intent(Intent.ACTION_VIEW, Uri.parse(link)).addCategory(Intent.CATEGORY_BROWSABLE)))
        val intent = started(link).single()
        assertEquals("the whole link goes", link, intent.dataString)
        // Every app with an icon, this one too, answers a selector that only says MAIN.
        assertFalse(app.packageName in takers(intent))
    }

    @Test fun aFipsAddressNeverGoesOut() {
        val npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
        for (url in listOf("http://$npub.fips/", "https://$npub.fips:8080/a", "http://site.FIPS/")) assertEquals(url, emptyList<Intent>(), started(url))
    }
}
