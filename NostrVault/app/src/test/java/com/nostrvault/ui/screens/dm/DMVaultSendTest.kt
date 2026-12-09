package com.nostrvault.ui.screens.dm

import android.net.Uri
import com.nostrvault.ui.screens.BlossomMediaItem
import com.nostrvault.ui.screens.groups.GroupMediaSender
import io.mockk.mockk
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/** How each item of the DM + menu's tray goes out (DMVaultSend; Apple DMMediaSender.sendLocked). */
class DMVaultSendTest {
    private fun sha(c: Char) = c.toString().repeat(64)
    private fun vault(c: Char, url: String, mime: String? = "image/jpeg", file: File? = null) =
        BlossomMediaItem(sha256 = sha(c), displayUrl = url, localFile = file, mimeType = mime, size = 10,
            uploaded = null, lastModified = null, isLocal = file != null)

    @Test fun `a picked photo or video is locked as a kind 15`() {
        val uri = mockk<Uri>()
        assertEquals(DMVaultSend.Step.Lock(uri), DMVaultSend.plan(GroupMediaSender.Item.Picked(uri)))
    }

    @Test fun `a Vault item on a public server goes as its link, with an extension`() {
        val step = DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('a', "https://blossom.example/${sha('a')}")))
        assertEquals(DMVaultSend.Step.Link("https://blossom.example/${sha('a')}.jpg"), step)
        val video = DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('b', "https://blossom.example/${sha('b')}", "video/mp4")))
        assertEquals(DMVaultSend.Step.Link("https://blossom.example/${sha('b')}.mp4"), video)
    }

    @Test fun `a Vault item only on this phone is locked from its copy, never linked`() {
        val file = File.createTempFile("vault", ".mp4").apply { writeBytes(byteArrayOf(1, 2, 3)); deleteOnExit() }
        for (host in listOf("127.0.0.1:4869", "localhost:4869")) {
            val step = DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('c', "http://$host/${sha('c')}", "video/mp4", file)))
            assertEquals(DMVaultSend.Step.LockFile(file, video = true), step)
        }
        val photo = DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('d', "http://127.0.0.1:4869/${sha('d')}", "image/png", file)))
        assertEquals(DMVaultSend.Step.LockFile(file, video = false), photo)
    }

    @Test fun `a Vault item on a LAN or mesh desktop Vault is read from there and locked, never linked (Tron G1)`() {
        val lan = "https://192.168.4.20:4869/${sha('f')}"
        assertEquals(DMVaultSend.Step.FetchLock(lan, sha('f'), video = false), DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('f', lan))))
        val mesh = "https://npub1abc.fips/${sha('g')}"
        assertEquals(DMVaultSend.Step.FetchLock(mesh, sha('g'), video = true), DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('g', mesh, "video/mp4"))))
        val file = File.createTempFile("vault", ".jpg").apply { writeBytes(byteArrayOf(1)); deleteOnExit() }
        assertEquals(DMVaultSend.Step.LockFile(file, video = false), DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('h', lan, file = file))))
    }

    @Test fun `a device-only item whose copy is gone fails with a line for the tray`() {
        try {
            DMVaultSend.plan(GroupMediaSender.Item.Hosted(vault('e', "http://127.0.0.1:4869/${sha('e')}", file = File("/nope/gone"))))
            fail("should throw")
        } catch (e: IllegalStateException) {
            assertEquals(DMVaultSend.DEVICE_ONLY_MISSING, e.message)
        }
    }

    @Test fun `a link waits out the second so it sorts after the one before`() {
        assertEquals(0L, DMVaultSend.waitMs(nowMs = 5_000, stampSec = 5))
        assertEquals(300L, DMVaultSend.waitMs(nowMs = 5_700, stampSec = 6))
        assertTrue(DMVaultSend.waitMs(nowMs = 9_000, stampSec = 6) == 0L)
    }

    @Test fun `the DM screens use the shared + menu and the Picked or Hosted tray`() {
        val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "app/src/main").isDirectory }
        val dm = File(root, "app/src/main/java/com/nostrvault/ui/screens/dm")
        for (name in listOf("DMThreadScreen.kt", "NewMessageScreen.kt")) {
            val src = File(dm, name).readText()
            assertTrue(name, src.contains("ChatAttachMenu("))
            assertTrue(name, src.contains("DMAttachmentTray<GroupMediaSender.Item>"))
            assertTrue(name, src.contains("onVault = viewModel::attachVault"))
        }
        assertTrue("the old single photo button is gone", !File(dm, "DMThreadScreen.kt").readText().contains("DMPhotoButton("))
    }
}
