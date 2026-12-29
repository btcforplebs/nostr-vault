package com.nostrvault.data.local

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** A removed account's secrets leave the config copies that were set aside; everybody else's stay. Keys are made up. */
class ConfigCopiesTest {
    private val dir: File = Files.createTempDirectory("config-copies").toFile()
    private val copy = File(dir, CONFIG_SET_ASIDE + "1")
    private val hex = "a1".repeat(32)
    private val npub = "npub1gone"
    private val key = "5e".repeat(32)

    @After fun tearDown() { dir.deleteRecursively() }

    private fun forget(text: String, publicKey: String? = null): String {
        copy.writeText(text)
        assertTrue(ConfigCopies.forget(dir, npub, hex) { if (it == key) publicKey else null })
        assertEquals("no stray copy", listOf(copy.name), dir.list()!!.toList())
        return copy.readText()
    }

    @Test fun `the owner's key goes when that account was the owner`() {
        for (name in listOf(npub, hex)) assertFalse(key in forget("""{"ownerNpub":"$name","ownerHexKey":"$key","""))
        // The name was in the lost part, or is another way of writing it.
        assertFalse(key in forget("""{"ownerHexKey" : "$key","acc""", hex))
    }

    @Test fun `somebody else's key stays`() {
        val text = """{"ownerNpub":"npub1other","ownerHexKey":"$key","accountNpubs":["$npub"],"""
        assertEquals(text, forget(text, "b2".repeat(32)))
        assertEquals(text, forget(text))
    }

    @Test fun `only its own signer link goes, also from a text cut off in it`() {
        fun link(who: String, n: Int) = """"$who":{"bunkerURI":"bunker://$n?a=\"$n","secret":"secret$n","clientSecretKey":"client$n"}"""
        val left = forget("""{"accountSigningModes":{"$npub":"nip46"},"accountBunkerConfigs":{${link(npub, 1)},${link("npub1other", 2)}},""")
        for (s in listOf("bunker://1", "secret1", "client1")) assertFalse(s, s in left)
        assertTrue(link("npub1other", 2) in left)
        assertFalse("secret1" in forget("""{"accountBunkerConfigs":{"$npub":{"secret":"secret1","bunk"""))
    }

    @Test fun `a copy that can't be opened is told`() {
        copy.mkdir()
        assertFalse(ConfigCopies.forget(dir, npub, hex) { null })
    }
}
