package com.nostrvault.relay

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Wallet › Zaps › "Zap buttons on posts" (wallet plan §2b), which replaced
 * the Appearance › Post buttons emoji field, and its one-time turn-on when the
 * first wallet connects.
 */
class ZapButtonsConfigTest {

    private val json = Json { ignoreUnknownKeys = true }
    private fun load(s: String) = json.decodeFromString(HavenConfig.serializer(), s)
    private fun roundTrip(c: HavenConfig) = load(json.encodeToString(HavenConfig.serializer(), c))

    @Test
    fun `an older config that never touched Post buttons keeps zap buttons on`() {
        val old = load("""{"ownerNpub":"npub1owner"}""")
        assertTrue(old.zapButtonsOn())
        assertFalse(old.zapButtonsAutoOnSettled())
    }

    @Test
    fun `an older config that removed the bolt stays off, even after connecting a wallet`() {
        val old = load("""{"ownerNpub":"npub1owner","postButtons":""}""")
        assertFalse(old.zapButtonsOn())
        assertTrue(old.zapButtonsAutoOnSettled())
        assertFalse(old.withWalletConnected().zapButtonsOn())
    }

    @Test
    fun `an older config with other emoji but the bolt reads as on`() {
        assertTrue(load("""{"postButtons":"🔥⚡️"}""").zapButtonsOn())
        assertTrue(load("""{"postButtons":"⚡"}""").zapButtonsOn())
        assertFalse(load("""{"postButtons":"🔥"}""").zapButtonsOn())
    }

    @Test
    fun `a new install starts off and the first wallet turns it on once`() {
        val fresh = HavenConfig.newInstall()
        assertFalse(fresh.zapButtonsOn())
        val connected = fresh.withWalletConnected()
        assertTrue(connected.zapButtonsOn())
        assertTrue(connected.zapButtonsAutoOnSettled())
        // Turned off by hand: a later wallet never turns it back on.
        val off = connected.withZapButtons(false)
        assertFalse(off.withWalletConnected().zapButtonsOn())
    }

    @Test
    fun `turning it off before any wallet uses up the auto-on`() {
        val off = HavenConfig.newInstall().withZapButtons(false)
        assertFalse(off.withWalletConnected().zapButtonsOn())
    }

    @Test
    fun `the switch and the flag survive a save and load`() {
        val back = roundTrip(HavenConfig.newInstall().withWalletConnected().withZapButtons(false))
        assertEquals(false, back.zapButtons)
        assertEquals(true, back.zapButtonsAutoOnDone)
        assertFalse(back.zapButtonsOn())
    }

    @Test
    fun `an older config stores no switch until someone sets it`() {
        val back = roundTrip(load("""{"ownerNpub":"npub1owner"}"""))
        assertNull(back.zapButtons)
        assertNull(back.zapButtonsAutoOnDone)
    }
}
