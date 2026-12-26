package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 0 zapped the selected amount and "1.5" zapped 15: amounts nobody typed. */
class CustomZapSheetTest {
    @Test fun `an empty box means the selected amount`() {
        assertEquals(100, zapSheetAmount("", 100))
        assertEquals(100, zapSheetAmount("  ", 100))
    }

    @Test fun `a typed amount is zapped as typed`() {
        assertEquals(42, zapSheetAmount("42", 100))
        assertEquals(1_000, zapSheetAmount("1,000", 100))
        assertEquals(1_000, zapSheetAmount("1.000", 100))
        assertEquals("Arabic digits", 500, zapSheetAmount("\u0665\u0660\u0660", 100))
        assertEquals(10_000_000, zapSheetAmount("10000000", 100))
    }

    @Test fun `anything else turns Zap off`() {
        for (typed in listOf("0", "1.5", "1,50", "-5", "1e3", "abc", "1\u066B000", "10000001", "9".repeat(20))) {
            assertEquals(typed, 0, zapSheetAmount(typed, 100))
        }
    }

    @Test fun `the sheet zaps that amount and the box keeps what was typed`() {
        val sheet = java.io.File("src/main/java/com/nostrvault/ui/components/CustomZapSheet.kt").readText()
        assertTrue("val effectiveAmount = zapSheetAmount(customAmount, selectedAmount)" in sheet)
        assertTrue("onZap(effectiveAmount," in sheet)
        assertTrue("enabled = effectiveAmount > 0" in sheet)
        assertFalse("isDigit" in sheet)
    }
}
