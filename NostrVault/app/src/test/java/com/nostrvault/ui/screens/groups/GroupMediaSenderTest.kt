package com.nostrvault.ui.screens.groups

import com.nostrvault.service.media.MediaDim
import com.nostrvault.data.model.groups.GroupImeta
import com.nostrvault.ui.screens.BlossomMediaItem
import com.nostrvault.ui.screens.BlossomPickMarks
import com.nostrvault.ui.screens.dm.DMPickedItem
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GroupMediaSenderTest {
    private fun sha(c: Char) = c.toString().repeat(64)
    private fun vault(c: Char, url: String = "https://blossom.example/${sha(c)}", mime: String? = "image/jpeg", size: Long? = 1234) =
        BlossomMediaItem(sha256 = sha(c), displayUrl = url, localFile = null, mimeType = mime, size = size,
            uploaded = null, lastModified = null, isLocal = false)
    private fun tray(vararg items: BlossomMediaItem) =
        items.mapIndexed { i, it -> DMPickedItem<GroupMediaSender.Item>(i.toLong(), GroupMediaSender.Item.Hosted(it)) }
    private fun hostedOf(item: GroupMediaSender.Item) = GroupMediaSender.hosted((item as GroupMediaSender.Item.Hosted).item)

    @Test fun `several items go out as ONE message, a link and an imeta each, in the order picked`() = runBlocking {
        val posts = mutableListOf<Pair<String, List<List<String>>>>()
        val progress = mutableListOf<String?>()
        val out = GroupMediaSender.send(
            tray(vault('a'), vault('b', mime = "video/mp4"), vault('c', mime = "image/png")), "  look ",
            upload = ::hostedOf, onProgress = { progress += it },
        ) { content, imetas -> posts += content to imetas; null }
        assertTrue(out.sent)
        assertEquals(1, posts.size)
        val (content, imetas) = posts.single()
        assertEquals(
            "look\nhttps://blossom.example/${sha('a')}.jpg\nhttps://blossom.example/${sha('b')}.mp4\nhttps://blossom.example/${sha('c')}.png",
            content,
        )
        assertEquals(
            listOf(
                listOf("imeta", "url https://blossom.example/${sha('a')}.jpg", "m image/jpeg", "x ${sha('a')}", "size 1234"),
                listOf("imeta", "url https://blossom.example/${sha('b')}.mp4", "m video/mp4", "x ${sha('b')}", "size 1234"),
                listOf("imeta", "url https://blossom.example/${sha('c')}.png", "m image/png", "x ${sha('c')}", "size 1234"),
            ),
            imetas,
        )
        assertEquals(listOf("Uploading 1 of 3…", "Uploading 2 of 3…", "Uploading 3 of 3…", null), progress)
        // What the chat reads back from that message: two photos and a video, the words kept.
        val parts = GroupChatMedia.parts(content, GroupImeta.list(imetas))
        assertEquals(2, parts.images.size)
        assertEquals(1, parts.videos.size)
        assertEquals("look", parts.text)
    }

    @Test fun `one failed upload sends nothing and names the item that failed`() = runBlocking {
        var posted = 0
        val out = GroupMediaSender.send(
            tray(vault('a'), vault('b'), vault('c')), "hi",
            upload = { if (hostedOf(it).sha256 == sha('b')) throw IllegalStateException("No server took it.") else hostedOf(it) },
        ) { _, _ -> posted++; null }
        assertFalse(out.sent)
        assertEquals(0, posted)
        assertEquals(mapOf(1L to "No server took it."), out.failed)
        assertNull(out.sendError)
    }

    @Test fun `a failure with no words of its own still gets a reason`() = runBlocking {
        val out = GroupMediaSender.send(tray(vault('a')), "", upload = { throw RuntimeException() }) { _, _ -> null }
        assertEquals(mapOf(0L to GroupMediaSender.UPLOAD_FAILED), out.failed)
    }

    @Test fun `the relay's refusal comes back as the send error, with nothing marked failed`() = runBlocking {
        val out = GroupMediaSender.send(tray(vault('a')), "hi", upload = ::hostedOf) { _, _ -> "You're not in this group." }
        assertFalse(out.sent)
        assertEquals("You're not in this group.", out.sendError)
        assertTrue(out.failed.isEmpty())
    }

    @Test fun `words alone are one message with no imeta`() = runBlocking {
        var got: Pair<String, List<List<String>>>? = null
        val out = GroupMediaSender.send(emptyList(), " hi ", upload = ::hostedOf) { c, i -> got = c to i; null }
        assertTrue(out.sent)
        assertEquals("hi" to emptyList<List<String>>(), got)
    }

    @Test fun `imeta carries dim only when both sides are known`() {
        val base = GroupMediaSender.Uploaded("https://b.example/x.jpg", "image/jpeg", sha('a'), 10, 4000, 3000)
        assertEquals(listOf("imeta", "url https://b.example/x.jpg", "m image/jpeg", "x ${sha('a')}", "size 10", "dim 4000x3000"), base.imeta())
        assertEquals(listOf("imeta", "url https://b.example/x.jpg", "m image/jpeg"), base.copy(sha256 = null, size = 0, height = null).imeta())
        assertEquals(4f / 3f, GroupImeta.list(listOf(base.imeta())).single().ratio)
    }

    @Test fun `a photo taken on its side is measured as shown`() {
        assertEquals(3000 to 4000, MediaDim.turned(4000, 3000, 90))
        assertEquals(4000 to 3000, MediaDim.turned(4000, 3000, 180))
        assertNull(MediaDim.turned(0, 3000, 0))
    }

    @Test fun `a Vault item's type is worked out when its server only says image or video`() {
        assertEquals("video/mp4", GroupMediaSender.hostedMime(vault('a', mime = "video")))
        assertEquals("image/png", GroupMediaSender.hostedMime(vault('a', url = "https://b.example/${sha('a')}.png", mime = "image")))
        assertEquals("image/jpeg", GroupMediaSender.hostedMime(vault('a', mime = "image")))
    }

    @Test fun `only this device's relay counts as not reachable by others`() {
        assertTrue(GroupMediaSender.isLoopback("http://127.0.0.1:3355/${sha('a')}"))
        assertTrue(GroupMediaSender.isLoopback("http://localhost:3355/${sha('a')}"))
        assertFalse(GroupMediaSender.isLoopback("https://blossom.example/${sha('a')}"))
        assertFalse(GroupMediaSender.isLoopback("https://localhost.example.com/${sha('a')}"))
    }

    @Test fun `a desktop Vault link on your own network or the mesh is never posted as it is (Tron G1)`() {
        for (url in listOf(
            "https://192.168.4.20:4869/${sha('a')}", "http://10.0.0.5/${sha('a')}", "https://172.20.1.1/${sha('a')}",
            "https://169.254.3.3/${sha('a')}", "https://100.101.102.103/${sha('a')}", "https://mac-mini.local/${sha('a')}",
            "https://mac.tail1234.ts.net/${sha('a')}", "https://npub1abc.fips/${sha('a')}", "https://NPUB1ABC.FIPS./${sha('a')}",
            "https://[fd12::1]:4869/${sha('a')}", "https://[fe80::1]/${sha('a')}", "http://127.0.0.1:3355/${sha('a')}",
            "not a url at all",
        )) assertTrue(url, GroupMediaSender.onlyYouCanOpen(url))
        for (url in listOf("https://blossom.example/${sha('a')}", "https://10.example.com/${sha('a')}", "https://vault.loge.media/${sha('a')}"))
            assertFalse(url, GroupMediaSender.onlyYouCanOpen(url))
    }

    @Test fun `a LAN Vault item uses this phone's copy, else is read from the desktop Vault, never linked`() {
        val lan = "https://192.168.4.20:4869/${sha('a')}"
        assertEquals(GroupMediaSender.Source.Fetch(lan), GroupMediaSender.source(vault('a', url = lan)))
        val file = java.io.File.createTempFile("vault", ".jpg").apply { writeBytes(byteArrayOf(1)); deleteOnExit() }
        assertEquals(GroupMediaSender.Source.Copy(file), GroupMediaSender.source(vault('a', url = lan).copy(localFile = file)))
        assertEquals(GroupMediaSender.Source.Link, GroupMediaSender.source(vault('a')))
        // This phone's relay with no copy here: nothing to read it from.
        val gone = runCatching { GroupMediaSender.source(vault('a', url = "http://127.0.0.1:3355/${sha('a')}")) }.exceptionOrNull()
        assertEquals(GroupMediaSender.DEVICE_ONLY, gone?.message)
    }

    @Test fun `a desktop Vault read is kept only when its bytes match the picked hash`() {
        val bytes = "photo bytes".toByteArray()
        val good = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        okhttp3.mockwebserver.MockWebServer().use { server ->
            server.enqueue(okhttp3.mockwebserver.MockResponse().setBody(okio.Buffer().write(bytes)))
            server.enqueue(okhttp3.mockwebserver.MockResponse().setBody(okio.Buffer().write(bytes)))
            server.enqueue(okhttp3.mockwebserver.MockResponse().setResponseCode(404))
            val client = okhttp3.OkHttpClient()
            val dest = java.io.File.createTempFile("fetch", ".tmp").apply { deleteOnExit() }
            GroupMediaSender.fetchCopy(server.url("/$good").toString(), good, dest, client)
            assertTrue(dest.readBytes().contentEquals(bytes))
            for (sha in listOf(sha('b'), good)) {
                val err = runCatching { GroupMediaSender.fetchCopy(server.url("/$sha").toString(), sha, dest, client) }.exceptionOrNull()
                assertEquals(GroupMediaSender.FETCH_FAILED, err?.message)
                assertFalse("a refused read leaves nothing behind", dest.exists())
            }
        }
    }

    @Test fun `Vault marks keep tap order, come off on a second tap and stop at the limit`() {
        val (a, b, c) = listOf(vault('a'), vault('b'), vault('c'))
        var marked = BlossomPickMarks.toggle(emptyList(), b, 2)
        marked = BlossomPickMarks.toggle(marked, a, 2)
        assertEquals(listOf(b, a), marked)
        assertEquals("full: a third tap marks nothing", listOf(b, a), BlossomPickMarks.toggle(marked, c, 2))
        assertEquals(listOf(a), BlossomPickMarks.toggle(marked, b, 2))
    }
}
