package com.nostrvault.service

import com.nostrvault.data.model.FeedProfile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ZapAddressTest {
    private val lnurl = "LNURL1DP68GURN8GHJ7MRWW4EXCTNXD9SHG6NPVCHXXMMD9AKXUATJDSKHQCTE8AEK2UMND9HKU0TZXQENZVF3XS6RVDEJXCMRSE3HXUERXDMZX56NGWP5V3NXZEPN8YE"

    @Test fun bothSetGivesLud16() {
        assertEquals("binsky@new.wallet", ZapAddress.of("binsky@new.wallet", lnurl))
        assertEquals("binsky@new.wallet", ZapAddress.of(FeedProfile(pubkey = "a", lud16 = "binsky@new.wallet", lud06 = lnurl)))
    }

    @Test fun lud06OnlyGivesTheLnurl() {
        val got = ZapAddress.of(null, lnurl)
        assertEquals("lnurl:$lnurl", got)
        assertEquals(lnurl, ZapAddress.bare(got!!))
        assertFalse(ZapAddress.isLightningAddress(got))
        assertEquals("lnurl:$lnurl", ZapAddress.of("  ", lnurl))
    }

    @Test fun lud16OnlyGivesLud16() {
        val got = ZapAddress.of("me@getalby.com", null)
        assertEquals("me@getalby.com", got)
        assertTrue(ZapAddress.isLightningAddress(got!!))
    }

    @Test fun noneGivesNull() {
        assertNull(ZapAddress.of(null, null))
        assertNull(ZapAddress.of(" ", ""))
        assertNull(ZapAddress.of(null as FeedProfile?))
    }

    @Test fun lnurlInLud16IsStillLud16() {
        assertEquals(lnurl, ZapAddress.of(lnurl, "lnurl1old"))
        assertFalse(ZapAddress.isLightningAddress(lnurl))
    }

    @Test fun unpayableLud16FallsBackToLud06() {
        assertEquals("lnurl:$lnurl", ZapAddress.of("not an address", lnurl))
    }
}
