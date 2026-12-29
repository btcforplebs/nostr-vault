package com.nostrvault.fips

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.audio.ValueStreamSwitches
import com.nostrvault.service.groups.FakePrefs
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * Android can start the app with no screen (a widget, a job, the relay after a kill), and then nothing has read the
 * saved config yet. A linked phone's settings file was applied to the defaults and saved: the account was gone and the
 * app opened on the welcome screen (Tao, 2026-12-26).
 */
class CopySettingsBeforeLoadTest {
    private val dir: File = Files.createTempDirectory("copy-before-load").toFile()
    private val context = mockk<Context> {
        every { filesDir } returns dir
        every { getSharedPreferences(ValueStreamSwitches.PREFS, any()) } returns FakePrefs()
    }
    private val configFile = File(dir, "nostrvault_config.json")
    private val owner = "npub1sg6plzptd64u62a878hep2kev88swjh3tw00gjsfl8f237lmu63q0uf63m"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val store = ConfigStore(context).apply {
        keyVault = object : ConfigStore.KeyVault {
            override fun read(hexPubkey: String): String? = null
            override fun write(hexKey: String, hexPubkey: String) = true
            override fun forgetOwner(hexPubkey: String?, npub: String) = Unit
        }
        publicKeyOf = { null }
    }

    init {
        configFile.writeText("""{"ownerNpub":"$owner","hasCompletedSetup":true,"dmRelays":["wss://mine.example"]}""")
    }

    @After
    fun tearDown() {
        scope.cancel()
        dir.deleteRecursively()
    }

    private fun savedOwner() = configFile.readText().contains(owner)

    @Test
    fun `a linked phone's settings wait until the saved config is read`() = runBlocking {
        val theirs = CopySettings.keys(HavenConfig(dmRelays = listOf("wss://theirs.example")))
        File(dir, CopySettings.FILE).writeText(CopySettings.file(theirs, System.currentTimeMillis() / 1000 - 60))
        val baseline = object : CopySettingsSync.Baseline {
            override var keys: String? = null
            override var at = 0L
        }
        val sync = CopySettingsSync({ dir }, store, baseline, scope)

        sync.start()
        sync.syncNow()
        delay(1_000)
        assertTrue("the account must still be in the file", savedOwner())
        assertEquals("nothing was taken in yet", 0L, baseline.at)

        store.reload()
        withTimeout(5_000) { store.config.first { it.dmRelays == listOf("wss://theirs.example") } }
        withTimeout(5_000) { while (!configFile.readText().contains("theirs.example")) delay(20) }
        assertEquals(owner, store.config.value.ownerNpub)
        assertTrue(savedOwner())
    }

    @Test
    fun `a change made before the config is read keeps the account`() = runBlocking {
        store.updateAsync { it.copy(showReposts = false) }

        assertEquals(owner, store.config.value.ownerNpub)
        assertTrue(store.config.value.hasCompletedSetup)
        assertTrue(savedOwner())
    }

    @Test
    fun `opening the app again keeps a change that is still being saved`() = runBlocking {
        store.loadIfNeeded()
        store.updateAsync { it.copy(dmRelays = listOf("wss://theirs.example")) }
        // The file as it was before that save landed.
        configFile.writeText("""{"ownerNpub":"$owner","hasCompletedSetup":true,"dmRelays":["wss://mine.example"]}""")

        store.loadIfNeeded()

        assertEquals(listOf("wss://theirs.example"), store.config.value.dmRelays)
        assertEquals(owner, store.config.value.ownerNpub)
    }

    @Test
    fun `a key the store could not give at first is there after opening the app again`() {
        var works = false
        store.keyVault = object : ConfigStore.KeyVault {
            override fun read(hexPubkey: String): String? = if (works) "5e".repeat(32) else null
            override fun write(hexKey: String, hexPubkey: String) = true
            override fun forgetOwner(hexPubkey: String?, npub: String) = Unit
        }
        store.loadIfNeeded()
        assertEquals(null, store.config.value.ownerHexKey)
        works = true
        store.loadIfNeeded()
        assertEquals("5e".repeat(32), store.config.value.ownerHexKey)
    }

    @Test
    fun `a save before the config is read keeps the account`() = runBlocking {
        store.save()

        assertTrue(savedOwner())
    }
}
