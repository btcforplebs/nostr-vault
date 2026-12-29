package com.nostrvault.fips

import com.nostrvault.relay.HavenConfig
import org.junit.Assert.assertEquals
import org.junit.Test

/** Which files a catch-up may move, from the switches on Your devices and the network. */
class CopyFilesSwitchTest {
    private fun allowed(keep: Boolean?, wifiOnly: Boolean?, onWiFi: Boolean, spare: Boolean = false) =
        CopyFilesSwitch.allowed(HavenConfig(keepFullCopy = keep, fullCopyWifiOnly = wifiOnly, fipsShareRelay = spare), onWiFi)
            .let { it.take to it.give }

    @Test
    fun `keep everything decides taking, Wi-Fi decides both`() {
        assertEquals("as installed, on Wi-Fi", true to true, allowed(null, null, onWiFi = true))
        assertEquals("as installed, on mobile data", false to false, allowed(null, null, onWiFi = false))
        assertEquals("off: takes none, still hands over its own", false to true, allowed(false, null, onWiFi = true))
        assertEquals("mobile data allowed", true to true, allowed(true, false, onWiFi = false))
        assertEquals("off, mobile data allowed", false to true, allowed(false, false, onWiFi = false))
        assertEquals("a spare phone keeps everything", true to true, allowed(false, null, onWiFi = true, spare = true))
    }
}
