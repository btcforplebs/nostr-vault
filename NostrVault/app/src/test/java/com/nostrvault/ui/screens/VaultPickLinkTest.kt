package com.nostrvault.ui.screens

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BlobDescriptor
import com.nostrvault.service.BlossomService
import com.nostrvault.service.FileType
import com.nostrvault.service.NostrService
import com.nostrvault.service.StatsService
import com.nostrvault.ui.screens.groups.GroupMediaSender
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** "From your Vault": the link a pick gets is on a server that has the file. */
class VaultPickLinkTest {
    @get:Rule val tmp = TemporaryFolder()

    private val sha = "ab".repeat(32)
    private val me = "1".repeat(64)
    private val one = "https://one.example"
    private val two = "https://two.example"

    private fun picker(lists: Map<String, List<BlobDescriptor>?>, onPhone: Boolean = false): BlossomPickerMedia {
        val cfg = mockk<HavenConfig>(relaxed = true) {
            every { activeBlossomMirrors } returns lists.keys.toList()
            every { relayDataDir } returns tmp.root.path
            every { blossomPath } returns "blossom"
            every { localBlossomBaseURL } returns "ws://127.0.0.1:3355"
        }
        if (onPhone) File(tmp.root, "blossom").apply { mkdirs() }.let { File(it, "$sha.jpg").writeText("jpeg") }
        val stats = mockk<StatsService>(relaxed = true) {
            every { detectFileType(any()) } returns FileType.IMAGE
            coEvery { blobListOrNull(me, "ws://127.0.0.1:3355") } returns emptyList()
            for ((base, list) in lists) coEvery { blobListOrNull(me, base) } returns list
        }
        return BlossomPickerMedia(
            mockk<ConfigStore>(relaxed = true) { every { config } returns MutableStateFlow(cfg) },
            mockk<NostrService>(relaxed = true) { every { ownerHexPubkey } returns me },
            mockk<BlossomService>(relaxed = true) { every { localBlossomURL() } returns "http://127.0.0.1:3355" },
            stats,
        )
    }

    private fun blob(server: String) = BlobDescriptor(sha256 = sha, url = "$server/$sha.jpg", type = "image/jpeg")

    @Test fun `a file only on the second server is linked there`() = runBlocking {
        val item = picker(mapOf(one to emptyList(), two to listOf(blob(two)))).load().single()
        assertEquals("$two/$sha", item.displayUrl)
        val here = picker(mapOf(one to emptyList(), two to listOf(blob(two))), onPhone = true).load().single()
        assertEquals("$two/$sha", here.displayUrl)
    }

    @Test fun `the first server that has it wins, and a desktop vault only when nobody else does`() = runBlocking {
        val lan = "http://192.168.1.20:3355"
        assertEquals("$one/$sha", picker(mapOf(lan to listOf(blob(lan)), one to listOf(blob(one)), two to listOf(blob(two)))).load().single().displayUrl)
        assertEquals("$lan/$sha", picker(mapOf(lan to listOf(blob(lan)), one to emptyList())).load().single().displayUrl)
    }

    @Test fun `a file only on this phone keeps a private link, so sending it uploads it`() = runBlocking {
        val item = picker(mapOf(one to emptyList(), two to emptyList()), onPhone = true).load().single()
        assertTrue(item.displayUrl, GroupMediaSender.onlyYouCanOpen(item.displayUrl))
        assertTrue(GroupMediaSender.source(item) is GroupMediaSender.Source.Copy)
    }

    @Test fun `servers that don't answer are not an empty library`() {
        assertThrows(ServersUnreachable::class.java) { runBlocking { picker(mapOf(one to null)).load() } }
        assertEquals(emptyList<BlossomMediaItem>(), runBlocking { picker(mapOf(one to emptyList())).load() })
        // What is on this phone still shows.
        assertEquals(1, runBlocking { picker(mapOf(one to null), onPhone = true).load() }.size)
    }
}
