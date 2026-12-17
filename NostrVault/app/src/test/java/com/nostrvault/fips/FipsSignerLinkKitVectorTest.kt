package com.nostrvault.fips

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * fips-signer-kit `vectors/links.json` (copied from fips-signer-kit main ddc4cd1), the parse rules of
 * PLANS/MESHIGN_FIPS_LOGIN_SPEC_2026_12_17.md §1.1. Twin of Apple's BunkerURIKitVectorTests and web's
 * fips-link.test.mjs. A broken link is one that names FIPS but doesn't parse: goLink refuses it whole.
 */
class FipsSignerLinkKitVectorTest {
    private val kit: JsonObject = Json.parseToJsonElement(
        javaClass.classLoader!!.getResource("fips-signer-kit/links.json")!!.readText()
    ).jsonObject

    @Test
    fun everyValidLinkParsesToItsParts() {
        val valid = kit["valid"]!!.jsonArray
        assertTrue(valid.size >= 14)
        for (v in valid.map { it.jsonObject }) {
            val uri = v["uri"]!!.jsonPrimitive.content
            val note = v["note"]?.jsonPrimitive?.content ?: uri
            val l = FipsSignerLink.parse(uri)
            assertNotNull(note, l)
            assertEquals(note, v["signer"]!!.jsonPrimitive.content, l!!.signerPubkey)
            assertEquals(note, v["node"]!!.jsonPrimitive.content, l.node)
            assertEquals(note, v["port"]!!.jsonPrimitive.int, l.port)
            assertEquals(note, v["addrs"]!!.jsonArray.map { it.jsonPrimitive.content }, l.addrs)
        }
    }

    @Test
    fun everyBrokenLinkIsRefusedWhole() {
        for (v in kit["broken"]!!.jsonArray.map { it.jsonObject }) {
            val uri = v["uri"]!!.jsonPrimitive.content
            val why = v["why"]!!.jsonPrimitive.content
            assertTrue(why, FipsSignerLink.namesFips(uri))
            assertNull(why, FipsSignerLink.parse(uri))
            // Never handed on to Go (and its relay=): goLink throws before any engine work.
            try {
                FipsSignerLink.goLink(uri)
                throw AssertionError("goLink took a broken link: $why")
            } catch (_: FipsSignerLink.Failure) {}
        }
    }

    @Test
    fun notFipsIsNeverReadAsFips() {
        for (u in kit["not_fips"]!!.jsonArray.map { it.jsonPrimitive.content }) {
            assertFalse(u, FipsSignerLink.namesFips(u))
            assertNull(u, FipsSignerLink.parse(u))
        }
    }
}
