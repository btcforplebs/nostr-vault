package com.nostrvault.service.nsitehost

import com.nostrvault.fips.MeshPortRoute
import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** What is believed of the Vault's answers and of FIPS Node's. */
class NsiteVaultTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun event(pubkey: String = ME, tags: String = """[["d","blog"],["path","/index.html","$SHA_A"]]""") =
        Json.parseToJsonElement("""{"id":"x","pubkey":"$pubkey","created_at":5,"kind":35128,"tags":$tags,"content":"","sig":"s"}""").jsonObject

    @Test
    fun `only a site the account signed is taken`() {
        assertNotNull(LiveNsiteVault.manifestOf(event(), ME) { true })
        assertNull("a bad signature", LiveNsiteVault.manifestOf(event(), ME) { false })
        assertNull("someone else's", LiveNsiteVault.manifestOf(event(OTHER), ME) { true })
        assertNull(LiveNsiteVault.manifestOf(event(tags = """"no list""""), ME) { true })
        assertNull(LiveNsiteVault.manifestOf(event(tags = """[["d","blog"],"x"]"""), ME) { true })
    }

    @Test
    fun `a file is kept only when it hashes to its name`() {
        val dir = File(tmp.root, "copies")
        var asked = 0
        var answer = "wrong"
        val blobs = NsiteBlobs(dir) { _, into -> asked++; into.writeText(answer); true }
        assertNull(blobs.get(SHA_A))
        assertEquals("nothing left behind", 0, dir.listFiles()!!.size)
        answer = "one"
        assertEquals("one", blobs.get(SHA_A)!!.readText())
        blobs.get(SHA_A)
        assertEquals("fetched once more, then kept", 2, asked)
        assertNull("not a hash, not a path", blobs.get("../$SHA_A"))
        assertEquals(2, asked)
        blobs.prune(listOf(NsiteSite(ME, "", "x", 8080, version = ver("r"))))
        assertEquals(1, dir.listFiles()!!.size)
        blobs.prune(emptyList())
        assertEquals(0, dir.listFiles()!!.size)
    }

    // A real pair.
    private val npub = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private val address = "fd33:1e92:fecc:90ef:1c96:ae8c:463a:fe6e"

    @Test
    fun `the node's address must be its own npub's`() {
        assertNotNull(MeshPortRoute.fipsAddress(npub))
        assertTrue(FipsNodeLink.isOwnAddress(npub, address))
        for (bad in listOf("fd33::1", "127.0.0.1", "example.com", "")) assertFalse(bad, FipsNodeLink.isOwnAddress(npub, bad))
        assertFalse(FipsNodeLink.isOwnAddress("npub1x", address))
    }

    @Test
    fun `FIPS Node's replies`() {
        fun listen(reply: String?) = FipsNodeLink.listenReply(reply, 12002)
        assertEquals(NsiteNode.Listen.Ok, listen("""{"ok":"listening","port":12002}"""))
        assertEquals("another site's port", NsiteNode.Listen.None, listen("""{"ok":"listening","port":12001}"""))
        assertEquals(NsiteNode.Listen.Refused("limit: 8 ports"), listen("""{"error":"limit","message":"8 ports"}"""))
        for (none in listOf(null, "", "x", "[]", "{}")) assertEquals(NsiteNode.Listen.None, listen(none))

        assertTrue(FipsNodeLink.isRunning("""{"ok":"status","read_ms_ago":12}"""))
        assertFalse("off", FipsNodeLink.isRunning("""{"ok":"status","read_ms_ago":null}"""))
        for (off in listOf(null, "", "{}", """{"error":"x"}""")) assertFalse(FipsNodeLink.isRunning(off))

        assertTrue(FipsNodeLink.refusedToShare(SecurityException("no")))
        assertTrue(FipsNodeLink.refusedToShare(IllegalStateException("sharing this FIPS node is turned off")))
        assertFalse(FipsNodeLink.refusedToShare(IllegalStateException("too many apps")))
    }
}
