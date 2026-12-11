package com.nostrvault.service.cashu

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files

/** NIP-87 counting, the vetted list, NUT-06 parsing and the empty-wallet undo (D3). */
class MintRecommendationsTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)
    private val stranger = "c".repeat(64)

    private fun ev(json: String): JsonObject = Json.parseToJsonElement(json).jsonObject

    private fun rec(author: String, vararg tags: String) =
        ev("""{"kind":38000,"pubkey":"$author","tags":[["k","38172"],${tags.joinToString(",")}]}""")

    @Test fun countsEachFollowOncePerMint() {
        val recs = listOf(
            rec(a, """["u","https://Mint.Example.com/","cashu"]"""),
            rec(a, """["u","https://mint.example.com"]"""), // same person again
            rec(b, """["u","https://mint.example.com"]"""),
            rec(stranger, """["u","https://mint.example.com"]"""), // not followed
            rec(b, """["u","http://evil.example.com"]"""), // not https
        )
        assertEquals(mapOf("https://mint.example.com" to 2), MintRecommendations.count(recs, setOf(a, b)))
    }

    @Test fun ignoresOtherKindsAndFedimint() {
        val fedimint = ev("""{"kind":38000,"pubkey":"$a","tags":[["k","38173"],["u","https://fed.example.com"]]}""")
        val note = ev("""{"kind":1,"pubkey":"$a","tags":[["k","38172"],["u","https://mint.example.com"]]}""")
        assertTrue(MintRecommendations.count(listOf(fedimint, note), setOf(a)).isEmpty())
    }

    @Test fun aOnlyRecommendationsResolveThroughTheAnnouncement() {
        val addr = "38172:${"d".repeat(64)}:mintpub"
        val recs = listOf(rec(a, """["a","$addr","wss://r","cashu"]"""))
        assertEquals(setOf(addr), MintRecommendations.addressesWithoutUrl(recs))
        val ann = ev("""{"kind":38172,"pubkey":"${"d".repeat(64)}","tags":[["d","mintpub"],["u","https://m.example.com/"]]}""")
        val byAddr = MintRecommendations.urlsByAddress(listOf(ann))
        assertEquals(mapOf("https://m.example.com" to 1), MintRecommendations.count(recs, setOf(a), byAddr))
    }

    @Test fun mergeKeepsVettedUnpickedAndSortsByFollows() {
        val list = MintRecommendations.merge(mapOf("https://other.example.com" to 3, "https://mint.macadamia.cash" to 1))
        assertEquals("https://other.example.com", list[0].url)
        assertEquals(3, list[0].followers)
        assertFalse(list[0].suggested)
        assertEquals("https://mint.macadamia.cash", list[1].url)
        assertTrue(list[1].suggested)
        // Every vetted mint is offered even with no recommendations at all.
        assertEquals(MintRecommendations.VETTED.map { it.url }.toSet(),
            MintRecommendations.merge(emptyMap()).map { it.url }.toSet())
        assertTrue(MintRecommendations.merge(emptyMap()).all { it.followers == 0 })
    }

    @Test fun normalizeMatchesTheEngine() {
        assertEquals("https://mint.example.com/Bitcoin", MintRecommendations.normalize(" https://MINT.example.com/Bitcoin/ "))
        assertEquals("http://localhost:3338", MintRecommendations.normalize("http://localhost:3338"))
        assertNull(MintRecommendations.normalize("http://mint.example.com"))
        assertNull(MintRecommendations.normalize("https://mint.example.com?x=1"))
        assertNull(MintRecommendations.normalize("https://u@mint.example.com"))
        assertNull(MintRecommendations.normalize("mint.example.com"))
    }

    @Test fun satSupportComesFromActiveKeysets() {
        val info = ev("""{"name":"Test","nuts":{"4":{"methods":null}}}""")
        val sat = ev("""{"keysets":[{"id":"00","unit":"sat","active":true}]}""")
        assertEquals(MintInfo("https://t", "Test", true), MintRecommendations.parseInfo("https://t", info, sat))
        // Only an inactive sat keyset, or only usd: no sats.
        val old = ev("""{"keysets":[{"id":"00","unit":"sat","active":false},{"id":"01","unit":"usd","active":true}]}""")
        val no = MintRecommendations.parseInfo("https://t.example.com", ev("{}"), old)
        assertFalse(no.sat)
        assertEquals("t.example.com", no.name)
    }

    /** A fake engine whose wallet has [mints] mints and [total] sats. */
    private class Engine(var mints: String, var total: Long) : CashuEngine {
        var closed = 0
        override fun open(path: String): ByteArray {
            java.io.File(path).writeText("{}")
            return """{"ok":true,"result":{"handle":1}}""".toByteArray()
        }
        override fun call(handle: Int, method: String, args: String): ByteArray = when (method) {
            "mints" -> """{"ok":true,"result":$mints}"""
            "balance" -> """{"ok":true,"result":{"total":$total}}"""
            else -> """{"ok":false,"code":"bad_args","error":"no"}"""
        }.toByteArray()
        override fun close(handle: Int) { closed++ }
    }

    @Test fun discardOnlyRemovesAnEmptyWallet() = runBlocking {
        val dir = Files.createTempDirectory("cashu").toFile()
        val engine = Engine("""["https://m"]""", 0)
        val wallets = CashuWallets(dir, engine)
        val w = wallets.wallet(a, create = true)
        assertTrue(wallets.exists(a))
        // A mint, or any sats: it stays.
        assertFalse(wallets.discardIfEmpty(a, w, w.mints(), w.balance().total))
        engine.mints = "[]"; engine.total = 5
        assertFalse(wallets.discardIfEmpty(a, w, w.mints(), w.balance().total))
        assertTrue(wallets.exists(a))
        // No mint and nothing in it: gone, and a later open makes a fresh one.
        engine.total = 0
        assertTrue(wallets.discardIfEmpty(a, w, w.mints(), w.balance().total))
        assertFalse(wallets.exists(a))
        assertEquals(1, engine.closed)
        assertTrue(wallets.wallet(a, create = true) !== w)
        dir.deleteRecursively()
        Unit
    }
}
