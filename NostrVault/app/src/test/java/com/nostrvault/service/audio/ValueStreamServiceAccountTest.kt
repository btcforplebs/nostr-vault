package com.nostrvault.service.audio

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletState
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.groups.FakePrefs
import com.nostrvault.service.music.PlayerTrack
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** The service across account switches: whose switch counts, and who owes what was heard. No wallet, so nothing is paid. */
@OptIn(ExperimentalCoroutinesApi::class)
class ValueStreamServiceAccountTest {
    private val amy = "a".repeat(64)
    private val ben = "b".repeat(64)
    private val artist = "d".repeat(64)
    private val account = MutableStateFlow(amy)
    private val prefs = FakePrefs()
    private val song = PlayerTrack("s", "Song", "Artist", null, "https://cdn.example.com/s.mp3", 300, source = AudioSource.NostrTrack("36787:$artist:one"))
    private var at = 0.0

    @Before fun on() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun off() = Dispatchers.resetMain()

    private fun service(): ValueStreamService {
        val nostr = mockk<NostrService>(relaxed = true) {
            every { profiles } returns MutableStateFlow(mapOf(artist to FeedProfile(pubkey = artist, lud16 = "artist@ln.example")))
            every { npubToHex("npub1amy") } returns amy
            every { npubToHex("npub1ben") } returns ben
        }
        val context = mockk<Context> { every { getSharedPreferences(any(), any()) } returns prefs }
        val store = mockk<ConfigStore> {
            every { activeAccountHexPubkey } returns account
        }
        val wallet = mockk<WalletStatus> { every { current() } returns WalletState() }
        return ValueStreamService(context, nostr, mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), wallet, store)
    }

    private fun oldSwitch(on: Boolean) = prefs.edit().putString("settings", """{"enabled":$on,"satsPerMinute":60}""").apply()

    /** The update's first start: [accounts] are the ones on the phone then. */
    private fun updated(vararg accounts: String = arrayOf(amy, ben)) {
        oldSwitch(true)
        ValueStreamSwitches.convertOnce(prefs) { accounts.toList() }
    }

    /** [seconds] of the song, a second per tick: 1 sat each at 60 a minute. */
    private fun ValueStreamService.hear(seconds: Int) = repeat(seconds) {
        at += 1
        Thread.sleep(2)
        observe(song, at, 1.0, true)
    }

    private fun ValueStreamService.owed(who: String): Long =
        ledger.value.owed[ValueStreamLedger.key(who, "artist@ln.example")]?.let { it.msat + it.inFlightMsat } ?: 0

    @Test
    fun turningItOffForOneAccountLeavesTheOtherOn() {
        updated()
        val s = service()
        assertTrue(s.settings.value.enabled)
        s.update(s.settings.value.copy(enabled = false))
        account.value = ben
        assertTrue("kept what the one switch said", s.settings.value.enabled)
        account.value = amy
        assertFalse(s.settings.value.enabled)
        assertFalse("after a restart too", service().settings.value.enabled)
        assertEquals("the rate is the device's", 60, s.settings.value.satsPerMinute)
    }

    @Test
    fun onlyTheAccountThatListenedOwes() {
        updated()
        val s = service()
        s.hear(11)   // the first tick only starts the song
        assertEquals(10_000, s.owed(amy))
        account.value = ben
        s.hear(5)
        assertEquals(10_000, s.owed(amy))
        assertEquals(5_000, s.owed(ben))
    }

    @Test
    fun whatPlaysWhileItIsOffIsNeverCounted() {
        updated()
        val s = service()
        s.hear(11)
        account.value = ben
        s.update(s.settings.value.copy(enabled = false))
        s.hear(20)
        account.value = amy
        s.hear(1)
        assertEquals(11_000, s.owed(amy))
        assertEquals(0, s.owed(ben))
    }

    @Test
    fun offForThisEpisodeIsForTheAccountThatTappedIt() {
        updated()
        val s = service()
        s.hear(1)
        s.setEpisodePaused(song.id, true)
        s.hear(5)
        assertEquals(0, s.owed(amy))
        account.value = ben
        s.hear(5)
        assertEquals(5_000, s.owed(ben))
    }

    @Test
    fun aRemovedAccountStartsOffWhenItComesBack() {
        updated()
        val s = service()
        s.forgetAccount(ben)
        account.value = ben
        assertFalse(s.settings.value.enabled)
    }

    /** The first song can come long after the update; an account added in between starts off. */
    @Test
    fun anAccountAddedBeforeTheFirstSongStartsOff() {
        updated(amy)
        val s = service()
        assertTrue(s.settings.value.enabled)
        account.value = ben
        assertFalse(s.settings.value.enabled)
        s.hear(5)
        assertEquals(0, s.owed(ben))
    }

    @Test
    fun theOldSwitchIsNotLostBeforeItIsConverted() {
        oldSwitch(true)
        val s = service()
        s.hear(5)
        assertFalse(s.settings.value.enabled)
        assertTrue(s.ledger.value.owed.isEmpty())
        ValueStreamSwitches.convertOnce(prefs) { listOf(amy) }
        assertTrue("the next start", service().settings.value.enabled)
    }

    @Test
    fun aTapBeforeItIsConvertedIsForThatAccountOnly() {
        oldSwitch(true)
        val s = service()
        s.update(s.settings.value.copy(enabled = true))
        assertTrue(s.settings.value.enabled)
        account.value = ben
        assertFalse(s.settings.value.enabled)
    }
}
