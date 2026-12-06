package com.nostrvault.data.podcast

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Per-show keys (F4 design §2, Tron review §7: M2, M3, S4, S6, L1, L3). Same cases as Apple MediaLogicTests
 * ShowKeyTests.swift.
 */
class ShowKeyRulesTest {
    private val show = "a".repeat(64)
    private val owner = "b".repeat(64)
    private val other = "c".repeat(64)

    private fun refusal(kind: Int, tags: List<List<String>> = emptyList(), show: String = this.show,
                        owner: String = this.owner, signed: Set<String> = emptySet(), safe: Boolean = true) =
        ShowKeyRules.refusal(kind, tags, show, owner, signed, safe)

    // ── L1 allowlist ──

    @Test
    fun onlyShowKindsAreSigned() {
        for (kind in listOf(0, 54, 10002, 10063, 10154)) assertNull("kind $kind", refusal(kind))
        for (kind in listOf(1, 3, 4, 7, 14, 1059, 1111, 9734, 24242, 30078, 10064, 10164, 7375)) {
            assertNotNull("kind $kind", refusal(kind))
        }
    }

    @Test
    fun showKeyEqualToOwnerIsRefused() {
        assertNotNull(refusal(54, show = owner, owner = owner.uppercase()))
    }

    @Test
    fun deletionOnlyOfWhatTheShowSigned() {
        val mine = "e1"
        assertNull(refusal(5, listOf(listOf("e", mine), listOf("k", "54")), signed = setOf(mine)))
        assertNotNull(refusal(5, listOf(listOf("e", "someone-else")), signed = setOf(mine)))
        assertNotNull(refusal(5, listOf(listOf("e", mine), listOf("k", "1")), signed = setOf(mine)))
        assertNull(refusal(5, listOf(listOf("a", "10154:$show:"))))
        assertNotNull(refusal(5, listOf(listOf("a", "30078:$owner:nv-show-key:$show"))))
        assertNotNull(refusal(5, listOf(listOf("a", "10154:$other:"))))
        assertNotNull("names nothing", refusal(5))
    }

    // ── M2 gate in the signer ──

    @Test
    fun profileEpisodesAndShowMetadataWaitForASafeKey() {
        for (kind in listOf(0, 54, 10154)) {
            assertEquals("kind $kind", ShowKeyRules.UNSAFE_REFUSAL, refusal(kind, safe = false))
            assertNull(refusal(kind, safe = true))
        }
        for (kind in listOf(10002, 10063)) assertNull(refusal(kind, safe = false))
        assertNotEquals(ShowKeyRules.UNSAFE_REFUSAL, refusal(1, safe = false))
    }

    // ── M2 read-back never from this device ──

    @Test
    fun readBackLeavesOutThisDeviceByHostAndNpub() {
        val v = ShowKeyRules::VaultCandidate
        val vaults = listOf(
            v("This Mac", "https://vault.me.com", "npub1self"),
            v("Same npub", "https://other-name.me.com", "npub1self"),
            v("Studio", "https://studio.me.com/", "npub1studio"),
            v("Mesh only", null, "npub1mesh"),
            v("", "https://Box.Me.com", null),
        )
        val got = ShowKeyRules.readBackVaults(vaults, "npub1self", listOf("VAULT.me.com/"))
        assertEquals(listOf("Studio", "box.me.com"), got.map { it.name })
        assertEquals("wss://studio.me.com/", got.first().base)
        assertEquals(
            "host alone still drops this phone's own Vault",
            listOf("Same npub", "Studio", "box.me.com"),
            ShowKeyRules.readBackVaults(vaults, null, listOf("wss://vault.me.com")).map { it.name },
        )
    }

    @Test
    fun meshOnlyUsersAreSteeredToExport() {
        val s = ShowKeyRules.Safety(canReadBack = false)
        assertFalse(s.canPublish)
        assertFalse(s.line.contains("Desktop Vault"))
        assertTrue(s.line.contains("export"))
    }

    @Test
    fun showNeedsACopyOffThisDeviceBeforePublishing() {
        var s = ShowKeyRules.Safety()
        assertFalse(s.canPublish)
        assertTrue(s.line.contains("only on this device"))
        s = s.copy(exported = true)
        assertTrue(s.canPublish)
        s = ShowKeyRules.Safety(readBackFrom = listOf("Studio Mac"))
        assertTrue(s.canPublish)
        assertTrue(s.line.contains("Studio Mac"))
    }

    // ── M3 restore ──

    @Test
    fun restoreVerdicts() {
        val d = ShowKeyRules.backupDTag(show)
        assertEquals(ShowKeyRules.RestoreVerdict.Ok, ShowKeyRules.restoreVerdict(owner, owner, d, show, setOf(show)))
        assertEquals(
            "a list that lost the show must not throw the key away",
            ShowKeyRules.RestoreVerdict.NotInList, ShowKeyRules.restoreVerdict(owner, owner, d, show, emptySet()),
        )
        assertEquals(ShowKeyRules.RestoreVerdict.NotInList, ShowKeyRules.restoreVerdict(owner, owner, d, show, null))
        assertTrue(ShowKeyRules.restoreVerdict(other, owner, d, show, setOf(show)) is ShowKeyRules.RestoreVerdict.Refused)
        assertTrue(ShowKeyRules.restoreVerdict(owner, owner, d, other, setOf(show)) is ShowKeyRules.RestoreVerdict.Refused)
        assertTrue(ShowKeyRules.restoreVerdict(owner, owner, d, null, setOf(show)) is ShowKeyRules.RestoreVerdict.Refused)
        assertTrue(ShowKeyRules.restoreVerdict(owner, owner, "nv-wallet", show, setOf(show)) is ShowKeyRules.RestoreVerdict.Refused)
    }

    @Test
    fun backupDTagRoundTrips() {
        assertEquals(show, ShowKeyRules.show(fromDTag = ShowKeyRules.backupDTag(show.uppercase())))
        assertNull(ShowKeyRules.show(fromDTag = "nv-show-key:nothex"))
    }

    @Test
    fun backupPayloadIsApplesJson() {
        val json = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }
        val apple = """{"nsec":"nsec1x","title":"T","created_at":42,"signed":["a"]}"""
        val p = json.decodeFromString(ShowKeyRules.BackupPayload.serializer(), apple)
        assertEquals(ShowKeyRules.BackupPayload("nsec1x", "T", 42, listOf("a")), p)
        assertTrue(json.encodeToString(ShowKeyRules.BackupPayload.serializer(), p).contains("\"created_at\":42"))
        assertNull(json.decodeFromString(ShowKeyRules.BackupPayload.serializer(), """{"nsec":"n","title":"","created_at":1}""").signed)
    }

    // ── S4 theft alarm ──

    @Test
    fun eventsNoDeviceSignedAreSuspects() {
        val seen = listOf(
            ShowTheftAlarm.Seen("mine", show, 54, 200),
            ShowTheftAlarm.Seen("THIEF", show, 0, 300),
            ShowTheftAlarm.Seen("old", show, 54, 50),
            ShowTheftAlarm.Seen("del", show, 5, 300),
            ShowTheftAlarm.Seen("x", other, 54, 300),
        )
        assertEquals(listOf("THIEF"), ShowTheftAlarm.suspects(seen, show, setOf("mine"), 100).map { it.id })
    }

    @Test
    fun publishLogMergesAndCaps() {
        var a = ShowPublishLog().adding("1").adding("2")
        val b = ShowPublishLog().adding("2").adding("3")
        a = a.merging(b)
        assertEquals(listOf("1", "2", "3"), a.ids)
        for (i in 0 until ShowPublishLog.CAP + 5) a = a.adding("n$i")
        assertEquals(ShowPublishLog.CAP, a.ids.size)
        assertEquals("n${ShowPublishLog.CAP + 4}", a.ids.last())
    }

    // ── S3 / S6 store ──

    private class MapBacking : ShowKeyStore.Backing {
        val map = LinkedHashMap<String, String>()
        override fun get(account: String) = map[account]
        override fun put(account: String, value: String): Boolean { map[account] = value; return true }
        override fun remove(account: String) = map.remove(account).let { true }
        override fun accounts() = map.keys.filter { it.startsWith(ShowKeyRules.STORE_PREFIX) }.toSet()
    }

    @Test
    fun anotherAccountCantSeeOrUseTheLastAccountsShowKeys() {
        val store = MapBacking()
        assertEquals(ShowKeyStore.SaveResult.Saved, ShowKeyStore.save("11".repeat(32), show, owner, store))
        assertEquals(emptyList<String>(), ShowKeyStore.shows(other, store))
        assertNull(ShowKeyStore.secretHex(show, other, store))
        assertTrue(ShowKeyStore.delete(show, other, exported = { _, _ -> true }, store = store))
        assertEquals("another owner's delete can't reach it", listOf(show), ShowKeyStore.shows(owner, store))
        assertEquals("11".repeat(32), ShowKeyStore.secretHex(show.uppercase(), owner.uppercase(), store))
        assertNull("a bare show entry belongs to no one", ShowKeyRules.show(fromAccount = "show-key-$show", owner = owner))
        assertNull("other credential entries are never shows", ShowKeyRules.show(fromAccount = "nsec-hex-$show", owner = owner))
    }

    @Test
    fun keyIsNeverOverwrittenAndOnlyAnExportUnlocksDeletion() {
        val store = MapBacking()
        assertEquals(ShowKeyStore.SaveResult.Saved, ShowKeyStore.save("11".repeat(32), show, owner, store))
        assertEquals(ShowKeyStore.SaveResult.AlreadyHeld, ShowKeyStore.save("11".repeat(32), show, owner, store))
        assertEquals(ShowKeyStore.SaveResult.Conflict, ShowKeyStore.save("22".repeat(32), show, owner, store))
        assertEquals("11".repeat(32), ShowKeyStore.secretHex(show, owner, store))
        assertFalse(ShowKeyStore.delete(show, owner, exported = { _, _ -> false }, store = store))
        assertEquals(listOf(show), ShowKeyStore.shows(owner, store))
        assertTrue(ShowKeyStore.delete(show, owner, exported = { s, o -> s == show && o == owner }, store = store))
        assertEquals(emptyList<String>(), ShowKeyStore.shows(owner, store))
    }

    /** Tron L3: the key goes in `nostrvault_credentials` (already excluded), and Factory Reset keeps it (S6). */
    @Test
    fun keysLiveInTheCredentialStoreAndSurviveFactoryReset() {
        val src = File("src/main/java/com/nostrvault/data/local/CredentialStore.kt").readText()
        val wipe = src.substringAfter("fun wipeAll()").substringBefore("} catch")
        assertTrue("wipeAll removes only what wipedByFactoryReset names", wipe.contains("ShowKeyRules.wipedByFactoryReset(prefs.all.keys)"))
        assertFalse("wipeAll must not clear() the whole store", wipe.contains(".clear()"))
        val store = File("src/main/java/com/nostrvault/data/podcast/ShowKeyStore.kt").readText()
        assertTrue(store.contains("CredentialStore.storeConfigSecret"))
        for (rules in listOf("backup_rules.xml", "data_extraction_rules.xml")) {
            assertFalse("no new pref file is included", File("src/main/res/xml/$rules").readText().contains("nv_show_keys"))
        }
    }

    /** Tron L3 on #3141: the S6 data-loss guard itself. */
    @Test
    fun factoryResetWipesEverythingButShowKeys() {
        val entries = listOf(
            "nsec-hex-$owner", "owner-key-password", "keychain-npub1x", "fips-mesh-nsec",
            ShowKeyRules.storeAccount(owner, show), ShowKeyRules.storeAccount(other, show),
        )
        assertEquals(listOf("nsec-hex-$owner", "owner-key-password", "keychain-npub1x", "fips-mesh-nsec"),
            ShowKeyRules.wipedByFactoryReset(entries))
    }

    @Test
    fun restoreKeepsTheNewestBackupPerShowAcrossVaults() {
        val d1 = ShowKeyRules.backupDTag(show)
        val d2 = ShowKeyRules.backupDTag(other)
        val events = listOf(Triple("old", d1, 1L), Triple("new", d1, 5L), Triple("same-new-from-desktop", d1, 3L), Triple("b", d2, 2L))
        val kept = ShowKeyRules.newestPerDTag(events) { it.second to it.third }.map { it.first }.toSet()
        assertEquals(setOf("new", "b"), kept)
    }

    @Test
    fun restoreTriesEveryCopyNewestFirst() {
        val d1 = ShowKeyRules.backupDTag(show)
        val events = listOf(Triple("old", d1, 1L), Triple("new", d1, 5L), Triple("mid", d1, 3L))
        assertEquals(listOf(listOf("new", "mid", "old")), ShowKeyRules.newestFirstPerDTag(events) { it.second to it.third }.map { g -> g.map { it.first } })
    }
}
