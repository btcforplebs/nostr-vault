package com.nostrvault.data.local

import android.content.Context
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.audio.ValueStreamSwitches
import com.nostrvault.service.groups.FakePrefs
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * D1: a config file that can't be read is set aside, not overwritten, and
 * saves land whole and newest-last. K2: the owner's secret key is kept in the
 * credential store, not in nostrvault_config.json.
 */
class ConfigStoreSaveTest {

    private val filesDir: File = Files.createTempDirectory("config-save").toFile()
    private val streamPrefs = FakePrefs()
    private val context = mockk<Context> {
        every { filesDir } returns this@ConfigStoreSaveTest.filesDir
        every { getSharedPreferences(ValueStreamSwitches.PREFS, any()) } returns streamPrefs
    }
    private val configFile = File(filesDir, "nostrvault_config.json")

    private val owner = "npub1sg6plzptd64u62a878hep2kev88swjh3tw00gjsfl8f237lmu63q0uf63m"
    private val ownerHex = HavenBridge.decodeNpub(owner)!!
    private val secret = "5e".repeat(32)

    /** An in-memory credential store; [works] false is a store that can't be opened. */
    private class FakeVault(var works: Boolean = true) : ConfigStore.KeyVault {
        val keys = mutableMapOf<String, String>()
        override fun read(hexPubkey: String) = if (works) keys[hexPubkey] else null
        override fun write(hexKey: String, hexPubkey: String): Boolean {
            if (works) keys[hexPubkey] = hexKey
            return works
        }
        val forgotten = mutableListOf<Pair<String?, String>>()
        override fun forgetOwner(hexPubkey: String?, npub: String) {
            forgotten += hexPubkey to npub
            hexPubkey?.let { keys.remove(it) }
        }
        var forgotEverything = false
        override fun forgetEverything() {
            forgotEverything = true
            keys.clear()
        }
    }

    /** Whether the store wiped the cache folder and every prefs file. */
    private var wipedOutside = false

    private val vault = FakeVault()

    @After
    fun tearDown() {
        filesDir.deleteRecursively()
    }

    /** The SharedPreferences files a store emptied. */
    private val clearedPrefs = mutableListOf<String>()

    private fun store() = ConfigStore(context).apply {
        keyVault = vault
        clearPrefs = { clearedPrefs += it }
        wipeOutsideFiles = { wipedOutside = true }
        publicKeyOf = { if (it == secret) ownerHex else null }
        reload()
    }

    private fun setAside() = filesDir.listFiles()!!.filter { it.name.startsWith("nostrvault_config.json.unreadable-") }

    @Test
    fun `an unreadable config is set aside, not lost`() {
        val damaged = """{"ownerNpub":"$owner","hasCompletedSetup":true,"accountNpubs":["""
        configFile.writeText(damaged)

        val store = store()
        assertFalse(store.config.value.hasCompletedSetup)
        runBlocking { store.save() }

        val aside = filesDir.listFiles()!!.filter { it.name.startsWith("nostrvault_config.json.unreadable-") }
        assertEquals(1, aside.size)
        assertEquals(damaged, aside[0].readText())
    }

    /** The switch is converted as the config loads, so an account added before the first song starts off. */
    @Test
    fun `only the accounts there at the update keep the old streaming switch`() = runBlocking {
        val (raw, added) = "a1".repeat(32) to "b2".repeat(32)
        streamPrefs.map["settings"] = """{"enabled":true}"""
        configFile.writeText("""{"ownerNpub":"$owner","hasCompletedSetup":true,"accountNpubs":["$raw"]}""")

        store().updateAsync { it.copy(accountNpubs = it.accountNpubs + HavenBridge.encodeNpub(added)!!) }
        store()

        assertEquals(mapOf(ownerHex to true, raw to true), ValueStreamSwitches.saved(streamPrefs)?.on)
    }

    @Test
    fun `an unreadable config leaves streaming off for whoever is set up next`() {
        streamPrefs.map["settings"] = """{"enabled":true}"""
        configFile.writeText("{broken")
        store()
        assertEquals(ValueStreamSwitches(), ValueStreamSwitches.saved(streamPrefs))
    }

    @Test
    fun `a save leaves no temp file and the last save is the newest config`() = runBlocking {
        val store = store()
        (1..50).map { n ->
            async(kotlinx.coroutines.Dispatchers.IO) {
                store.updateAsync { it.copy(relayPort = 4000 + n) }
            }
        }.awaitAll()
        val newest = store.config.value.relayPort
        assertEquals(newest, ConfigStore(context).apply { keyVault = vault; reload() }.config.value.relayPort)
        assertFalse(File(filesDir, "nostrvault_config.json.tmp").exists())
    }

    @Test
    fun `a new owner key goes to the credential store, not the file`() = runBlocking {
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner, ownerHexKey = secret) }

        assertFalse(configFile.readText().contains(secret))
        assertEquals(secret, vault.keys[ownerHex])
        assertEquals(secret, store().config.value.ownerHexKey)
    }

    @Test
    fun `a key an older build saved in the file moves to the credential store`() = runBlocking {
        configFile.writeText("""{"ownerNpub":"$owner","hasCompletedSetup":true,"ownerHexKey":"$secret"}""")

        val store = store()
        assertEquals(secret, store.config.value.ownerHexKey)
        store.save()

        assertFalse(configFile.readText().contains(secret))
        assertEquals(secret, vault.keys[ownerHex])
        val reopened = store()
        assertEquals(secret, reopened.config.value.ownerHexKey)
        assertTrue(reopened.config.value.hasCompletedSetup)
    }

    @Test
    fun `a key the credential store can't take never goes in the file, and the app is warned`() = runBlocking {
        vault.works = false
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner, ownerHexKey = secret) }

        assertFalse(configFile.readText().contains(secret))
        assertTrue(store.ownerKeyNotSaved.value)
        // Still signing this session: the key is in memory.
        assertEquals(secret, store.config.value.ownerHexKey)

        // Once the store works again, the next save puts it there and the warning goes.
        vault.works = true
        store.save()
        assertEquals(secret, vault.keys[ownerHex])
        assertFalse(store.ownerKeyNotSaved.value)
        assertFalse(configFile.readText().contains(secret))
    }

    @Test
    fun `a key an older build left in the file stays there while the credential store can't take it`() = runBlocking {
        // Older builds only left the key in the file when the store refused it: the file is the only copy on disk.
        configFile.writeText("""{"ownerNpub":"$owner","hasCompletedSetup":true,"ownerHexKey":"$secret"}""")
        vault.works = false

        val store = store()
        assertEquals(secret, store.config.value.ownerHexKey)
        store.save()

        assertTrue(configFile.readText().contains(secret))
        assertTrue(store.ownerKeyNotSaved.value)
        // A later save (any setting) keeps it too, and a relaunch still finds it.
        store.updateAsync { it.copy(relayPort = 4999) }
        assertTrue(configFile.readText().contains(secret))
        assertEquals(secret, store().config.value.ownerHexKey)
    }

    @Test
    fun `a key an older build left in the file comes out once the credential store takes it`() = runBlocking {
        configFile.writeText("""{"ownerNpub":"$owner","hasCompletedSetup":true,"ownerHexKey":"$secret"}""")
        vault.works = false
        val store = store()
        store.save()
        assertTrue(configFile.readText().contains(secret))

        vault.works = true
        store.save()
        assertEquals(secret, vault.keys[ownerHex])
        assertFalse(configFile.readText().contains(secret))
        assertFalse(store.ownerKeyNotSaved.value)
        // And it doesn't come back if the store refuses again later.
        vault.works = false
        store.updateAsync { it.copy(relayPort = 4998) }
        assertFalse(configFile.readText().contains(secret))
    }

    @Test
    fun `a new key replacing the file's old one is not written to the file`() = runBlocking {
        configFile.writeText("""{"ownerNpub":"$owner","hasCompletedSetup":true,"ownerHexKey":"$secret"}""")
        vault.works = false
        val store = store()
        val other = "6b".repeat(32)
        store.updateAsync { it.copy(ownerHexKey = other) }
        assertFalse(configFile.readText().contains(other))
        assertFalse(configFile.readText().contains(secret))
    }

    @Test
    fun `a saved key raises no warning`() = runBlocking {
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner, ownerHexKey = secret) }
        assertFalse(store.ownerKeyNotSaved.value)
    }

    @Test
    fun `a different key already stored for the owner is not overwritten`() = runBlocking {
        vault.keys[ownerHex] = "7a".repeat(32)
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner, ownerHexKey = secret) }
        assertEquals("7a".repeat(32), vault.keys[ownerHex])
        // Not saved anywhere on disk, then: kept out of the file, and the app warns.
        assertFalse(configFile.readText().contains(secret))
        assertTrue(store.ownerKeyNotSaved.value)
    }

    @Test
    fun `removing the owner key keeps it out of the file`() = runBlocking {
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner, ownerHexKey = secret) }
        store.updateAsync { it.copy(ownerHexKey = null) }
        assertNull(Regex("\"ownerHexKey\"").find(configFile.readText()))
    }

    @Test
    fun `a truncated config's owner key goes to the credential store, not back into plain text`() = runBlocking {
        configFile.writeText("""{"hasCompletedSetup":true,"ownerHexKey":"$secret","accountNpubs":[""")

        val store = store()
        store.save()

        assertEquals(secret, vault.keys[ownerHex])
        assertFalse(configFile.readText().contains(secret))
        assertEquals(1, setAside().size)
        assertFalse(setAside()[0].readText().contains(secret))
    }

    @Test
    fun `a config that parses but won't decode does not write its key back`() = runBlocking {
        configFile.writeText("""{"ownerNpub":"$owner","ownerHexKey":"$secret","relayPort":"not a number"}""")

        val store = store()
        store.save()

        assertEquals(secret, vault.keys[ownerHex])
        assertFalse(configFile.readText().contains(secret))
        assertFalse(setAside()[0].readText().contains(secret))
    }

    @Test
    fun `an unreadable config's key the store can't take stays in the set-aside copy`() = runBlocking {
        vault.works = false
        configFile.writeText("""{"ownerNpub":"$owner","ownerHexKey":"$secret",""")
        store().save()
        assertTrue(setAside()[0].readText().contains(secret))
    }

    @Test
    fun `factory reset forgets the owner key and the set-aside copies`() = runBlocking {
        configFile.writeText("{broken")
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner, ownerHexKey = secret) }
        assertEquals(1, setAside().size)

        store.resetApp()

        assertEquals(listOf<Pair<String?, String>>(ownerHex to owner), vault.forgotten)
        assertNull(vault.keys[ownerHex])
        assertTrue(setAside().isEmpty())
        assertFalse(configFile.exists())
        assertNull(store.config.value.ownerHexKey)
    }

    @Test
    fun `factory reset forgets what this phone last published, the hashtag cache and its fresh keys`() = runBlocking {
        val bases = File(filesDir, com.nostrvault.service.ListMerge.BASES_FILE)
        bases.writeText("""{"10063:abc":["https://m.example"],"10006:abc":["wss://a.example"]}""")
        val store = store()

        store.resetApp()

        // The next 10063 / 10006 / 10015 edit starts from the network's copy, not this phone's.
        assertFalse(bases.exists())
        assertEquals(listOf("interest_lists", "fresh_account_keys", "own_list_edits", "list_wipe_alarm"), clearedPrefs)
    }

    /** Bug hunt 2026-11-05 #2: "All your relay data will be lost" left DMs, notes, widgets and added accounts' keys. */
    @Test
    fun `factory reset wipes DM caches, the relay database, widgets and every stored key`() = runBlocking {
        val dmCache = File(filesDir, "dm_cache_${ownerHex}.json").apply { writeText("""[{"content":"a private message"}]""") }
        val db = File(filesDir, "relay_data/db/000001.vlog").apply { parentFile!!.mkdirs(); writeText("notes") }
        val blob = File(filesDir, "relay_data/blossom/abc").apply { parentFile!!.mkdirs(); writeText("media") }
        val widget = File(filesDir, "widget-snapshot.json").apply { writeText("""{"recent":["a note"]}""") }
        val profiles = File(filesDir, "nostrvault_data/profiles.json").apply { parentFile!!.mkdirs(); writeText("{}") }
        val added = "7a".repeat(32)
        vault.keys["added-account"] = added
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner, ownerHexKey = secret) }

        store.resetApp()

        for (f in listOf(dmCache, db, blob, widget, profiles)) assertFalse("${f.name} survived the reset", f.exists())
        assertTrue("files folder is empty: ${filesDir.list()?.toList()}", filesDir.list().isNullOrEmpty())
        assertTrue(vault.forgotEverything)
        assertTrue(vault.keys.isEmpty())
        assertTrue(wipedOutside)
    }

    @Test
    fun `forgetting list state with nothing saved yet is fine`() {
        val cleared = mutableListOf<String>()
        forgetListState(filesDir) { cleared += it }
        assertEquals(listOf("interest_lists", "fresh_account_keys", "own_list_edits", "list_wipe_alarm"), cleared)
    }

    @Test
    fun `after a factory reset nothing still in memory saves the old chats again`() = runBlocking {
        val chats = File(filesDir, "dm_cache_$ownerHex.json").apply { writeText("[]") }
        val aside = File(filesDir, "dm_cache_$ownerHex.json.unreadable-1").apply { writeText("[") }
        val store = store()
        store.updateAsync { it.copy(ownerNpub = owner) }
        store.resetApp()
        com.nostrvault.service.DMFiles.write(chats, "[1]")
        assertFalse(chats.exists() || aside.exists() || File(filesDir, "${chats.name}.tmp").exists())
    }

    @Test
    fun `a save says whether it went through, and a dropped signer stays stored until the file is without it`() = runBlocking {
        val held = mutableMapOf<String, String>()
        val store = store().apply {
            secretVault = object : ConfigStore.SecretVault {
                override fun read(account: String) = held[account]
                override fun write(account: String, value: String): Boolean { held[account] = value; return true }
                override fun delete(account: String): Boolean { held.remove(account); return true }
            }
        }
        store.updateAsync { it.copy(ownerNpub = owner, nwcURI = "nostr+walletconnect://x") }
        assertTrue(store.save())
        assertEquals(1, held.size)
        val blocked = File(filesDir, "nostrvault_config.json.tmp").apply { mkdir() }
        store.updateAsync { it.copy(nwcURI = null) }
        assertFalse(store.save())
        assertEquals("the file still names it", 1, held.size)
        blocked.delete()
        assertTrue(store.save())
        assertTrue(held.isEmpty())
    }
}
