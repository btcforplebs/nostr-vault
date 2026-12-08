package com.nostrvault.fips.nearby

import com.nostrvault.fips.FipsBridge
import com.nostrvault.fips.FipsStartOptions
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BleRulesTest {
    @Test fun psmIsTwoBytesLittleEndian() {
        assertArrayEquals(byteArrayOf(0x85.toByte(), 0x00), BleRules.encodePsm(0x0085))
        assertArrayEquals(byteArrayOf(0x34, 0x12), BleRules.encodePsm(0x1234))
        assertEquals(0x1234, BleRules.decodePsm(byteArrayOf(0x34, 0x12, 0x7f)))
        assertEquals(0xc0ff, BleRules.decodePsm(BleRules.encodePsm(0xc0ff)))
    }

    @Test fun noOrShortServiceDataIsPsmZero() {
        assertEquals(0, BleRules.decodePsm(null))
        assertEquals(0, BleRules.decodePsm(byteArrayOf(1)))
    }

    @Test fun advertsAreThrottledPerDevice() {
        assertTrue(BleRules.shouldReport(null, 0))
        assertFalse(BleRules.shouldReport(1_000, 2_000))
        assertTrue(BleRules.shouldReport(1_000, 4_000))
    }

    @Test fun bleFlagNeverReachesTheLibraryJson() {
        val json = FipsBridge.encodeOptions(FipsStartOptions(ble = true))
        assertFalse(json, json.contains("ble"))
    }
}
