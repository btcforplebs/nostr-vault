package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Auto-Mirror off, "Remove": only listed files, each through the delete-from-this-device check. */
class MirroredMediaRemoverTest {
    private val owner = "o".repeat(64)
    private val mirrored = "a".repeat(64)
    private val unproven = "b".repeat(64)
    private val byHand = "c".repeat(64)
    private val dir: File = Files.createTempDirectory("mirrorfree").toFile()
    private val vaultDir = File(dir, "blossom").apply { mkdirs() }
    private val config = MutableStateFlow(
        HavenConfig(ownerNpub = "npub1owner", blossomMirrors = listOf("https://cdn.example.com"), relayDataDir = dir.absolutePath, autoMirrorMedia = false),
    )
    private val listed = AutoMirrorSaved(dir = null)
    private val probed = java.util.Collections.synchronizedList(mutableListOf<String>())

    @After fun cleanUp() { dir.deleteRecursively() }

    private fun file(hash: String, size: Int) = File(vaultDir, hash).apply { writeBytes(ByteArray(size) { 1 }) }

    private fun remover(): MirroredMediaRemover {
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns config
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.ownerHexPubkey } returns owner
        every { nostr.serverLists } returns MutableStateFlow(mapOf(owner to emptyList()))
        val blossom = BlossomService(
            configStore, nostr, mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true),
            mirroredHere = listed,
        ).apply {
            serverOwner = { _, _ -> BlossomService.ServerOwner.OTHER }
            runBlocking { asideRestore.join() }
            // The server has every file but the unproven one.
            heldCopyProbe = { _, hash, _ -> probed += hash; hash != unproven }
        }
        return MirroredMediaRemover(blossom, configStore)
    }

    @Test fun `removes only listed files a server proves it holds, never a hand-saved one`() = runBlocking {
        val a = file(mirrored, 700)
        val b = file(unproven, 300)
        val c = file(byHand, 5_000)
        listed.record(mirrored)
        listed.record(unproven)
        val r = remover()

        assertEquals(MirroredMediaRemover.OnPhone(files = 2, bytes = 1_000), r.onPhone())
        r.removeAll()

        val run = r.run.value
        assertEquals(MirroredMediaRemover.Run(done = 2, total = 2, removed = 1, freedBytes = 700, kept = 1, finished = true), run)
        assertFalse(a.exists())
        assertTrue("no copy proven: it stays", b.exists())
        assertTrue("not Auto-Mirror's: never asked about", c.exists())
        assertFalse(byHand in probed)
        assertEquals("the kept one stays on the list for next time", listOf(unproven), listed.all())
        assertEquals("Freed 700 bytes (1 file). Kept 1 file: no media server proved it has a copy right now.", mirrorFreeResult(run))
    }

    @Test fun `nothing listed on this phone, nothing offered`() = runBlocking {
        file(byHand, 10)
        listed.record(mirrored) // listed, but already gone from the phone
        val r = remover()
        assertEquals(MirroredMediaRemover.OnPhone(0, 0), r.onPhone())
        assertEquals("a listed file that is gone comes off the list", emptyList<String>(), listed.all())
    }

    @Test fun `a file saved by hand after the list was read is left alone`() = runBlocking {
        val a = file(mirrored, 10)
        listed.record(mirrored)
        val r = remover()
        listed.forget(mirrored) // a hand save
        r.removeAll()
        assertTrue(a.exists())
        assertEquals(0, r.run.value.removed)
    }

    @Test fun `turning Auto-Mirror back on stops the removal`() = runBlocking {
        val a = file(mirrored, 10)
        listed.record(mirrored)
        config.value = config.value.copy(autoMirrorMedia = true)
        val r = remover()
        r.removeAll()
        assertTrue(a.exists())
        assertTrue(r.run.value.stopped)
    }

    @Test fun `the question names the real size`() {
        assertEquals("Remove 2.1 GB of mirrored media from this phone?", mirrorFreeQuestion(2_100_000_000))
        assertEquals("340 MB", mirrorFreeSize(340_400_000))
        assertEquals("12 KB", mirrorFreeSize(12_345))
    }

    @Test fun `the list keeps removals at once and adds only when saved`() {
        val d = Files.createTempDirectory("mirrorsaved").toFile()
        try {
            AutoMirrorSaved(d).apply { record(mirrored); record(unproven) }
            assertEquals("adds wait for the end of a run", emptyList<String>(), AutoMirrorSaved(d).all())
            AutoMirrorSaved(d).apply { record(mirrored); record(unproven); saveIfChanged() }
            AutoMirrorSaved(d).forget(mirrored)
            assertEquals(listOf(unproven), AutoMirrorSaved(d).all())
        } finally {
            d.deleteRecursively()
        }
    }
}
