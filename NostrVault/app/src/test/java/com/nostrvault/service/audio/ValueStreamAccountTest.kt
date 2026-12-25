package com.nostrvault.service.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Each account has its own streaming switch and pays only for what it listened to. The same cases run on iPhone and Mac
 * (`ValueStreamAccountTests.swift`).
 */
class ValueStreamAccountTest {
    private val amy = "a".repeat(64)
    private val ben = "b".repeat(64)
    private val on = ValueStreamLedger.Settings(enabled = true, satsPerMinute = 10, capPerEpisode = 500, capPerDay = 100)
    private val host = ValueStreamLedger.Recipient(name = "Host", address = "host@ln.example", split = 1)

    // ── The switch ──

    @Test
    fun onUpdateEveryAccountKeepsWhatTheOneSwitchSaid() {
        val wasOn = ValueStreamSwitches.load(null, old = true, accounts = setOf(amy, ben))!!
        assertTrue(wasOn.isOn(amy) && wasOn.isOn(ben))
        assertFalse("an account added later starts off", wasOn.isOn("c".repeat(64)))
        val wasOff = ValueStreamSwitches.load(null, old = false, accounts = setOf(amy, ben))!!
        assertFalse(wasOff.isOn(amy) || wasOff.isOn(ben))
    }

    @Test
    fun theOldSwitchIsReadOnceAndNotBeforeTheAccountsAreKnown() {
        assertNull(ValueStreamSwitches.load(null, old = true, accounts = emptySet()))
        val saved = ValueStreamSwitches.load(mapOf(amy to false), old = true, accounts = setOf(amy, ben))!!
        assertFalse(saved.isOn(amy) || saved.isOn(ben))
    }

    @Test
    fun oneAccountsSwitchLeavesTheOthersAlone() {
        val s = ValueStreamSwitches.load(null, old = true, accounts = setOf(amy, ben))!!.with(amy.uppercase(), false)
        assertFalse(s.isOn(amy))
        assertTrue(s.isOn(ben))
        assertFalse("no account: never on", s.with("", true).isOn(""))
    }

    @Test
    fun aRemovedAccountsSwitchIsForgotten() {
        assertEquals(mapOf(ben to true), ValueStreamSwitches(mapOf(amy to true, ben to true)).without(amy).on)
    }

    // ── Who pays ──

    private fun ValueStreamLedger.listened(account: String, minutes: Int): ValueStreamLedger =
        accrue(minutes * 60.0, on, listOf(host), "e", "d", 0, account).first

    private fun ValueStreamLedger.owes(account: String): List<Long> = due(true, emptyMap(), account).map { it.msat }

    @Test
    fun anAccountNeverPaysForWhatAnotherListenedTo() {
        var l = ValueStreamLedger().listened(amy, 6)
        assertEquals(emptyList<Long>(), l.owes(ben))
        l = l.listened(ben, 3)
        assertEquals(listOf(30_000L), l.owes(ben))
        assertEquals("host@ln.example", ValueStreamLedger.parts(l.due(true, emptyMap(), ben).single().address).second)
        val amy60 = l.due(true, emptyMap(), amy).single()
        assertEquals("still owed by the one who listened", 60_000L, amy60.msat)

        l = l.markInFlight(amy60.address, 60_000).settled(amy60.address, 60_000, 0, "e", "d")
        assertEquals(listOf(30_000L), l.owes(ben))
        assertEquals(emptyList<Long>(), l.owes(amy))
    }

    @Test
    fun theLimitsHoldForAllAccountsTogether() {
        var l = ValueStreamLedger().listened(amy, 6).listened(ben, 9)
        assertEquals(100, l.room(on, "e", "d"))
        for (account in listOf(ben, amy)) {
            for (d in l.due(true, emptyMap(), account, l.room(on, "e", "d"))) {
                l = l.markInFlight(d.address, d.msat).settled(d.address, d.msat, 0, "e", "d")
            }
        }
        assertEquals("90 by one and 10 by the other, not 150", 100L, l.paidPerDay["d"])
        assertEquals("the rest stays owed", listOf(50_000L), l.owes(amy))
        assertTrue(l.capped(on, "e", "d", ben))
    }

    /** An account with an empty wallet owes for weeks. That mustn't stop another one's streaming. */
    @Test
    fun whatOneAccountOwesDoesNotStopAnother() {
        val l = ValueStreamLedger().listened(amy, 10)
        assertTrue(l.capped(on, "e", "d", amy))
        assertFalse(l.capped(on, "e", "d", ben))
    }

    @Test
    fun whatIsInFlightCountsForEveryone() {
        val l = ValueStreamLedger().listened(amy, 10).markInFlight(ValueStreamLedger.key(amy, host.address), 100_000)
        assertEquals(0, l.room(on, "e", "d"))
        assertTrue(l.capped(on, "e", "d", ben))
    }

    // ── On update ──

    @Test
    fun whatWasOwedBeforeGoesToTheAccountInUse() {
        val l = ValueStreamLedger().listened("", 6).adopt(ben)
        assertEquals(listOf(60_000L), l.owes(ben))
        assertEquals(emptyList<Long>(), l.owes(""))
        assertEquals("only once", l, l.adopt(amy))
    }
}
