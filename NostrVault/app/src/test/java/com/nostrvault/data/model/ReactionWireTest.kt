package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** NIP-29 AV reactions (btcforplebs/nips#1): nostr.reaction, plus edufeed.call and our old nv.reaction. */
class ReactionWireTest {
    private fun enc(s: String) = s.toByteArray(Charsets.UTF_8)
    private val pk = "a".repeat(64)

    @Test fun sendsTheNipPayloadOnNostrReaction() {
        assertEquals("nostr.reaction", ReactionWire.TOPIC)
        val bytes = ReactionWire.encode("🔥", "k3f9x2ab")!!
        assertEquals("""{"t":"react","e":"🔥","n":"k3f9x2ab"}""", bytes.toString(Charsets.UTF_8))
        assertEquals(ReactionWire.Reaction("🔥", "k3f9x2ab"), ReactionWire.decode(bytes, "nostr.reaction"))
        assertNull(ReactionWire.encode("hello", "n1"))
        assertNull("empty nonce", ReactionWire.encode("🔥", ""))
    }

    @Test fun customEmojiCarriesItsImage() {
        val c = ReactionWire.Custom("party_parrot", "https://example.org/parrot.gif", "30030:$pk:party")
        val bytes = ReactionWire.encode(":party_parrot:", "n1", c)!!
        assertEquals(
            """{"t":"react","e":":party_parrot:","n":"n1","custom":{"shortcode":"party_parrot","url":"https://example.org/parrot.gif","set":"30030:$pk:party"}}""",
            bytes.toString(Charsets.UTF_8),
        )
        val r = ReactionWire.decode(bytes, "nostr.reaction")!!
        assertEquals(":party_parrot:", r.emoji)
        assertEquals(c, r.custom)
        assertNull("custom never goes to nv.reaction", ReactionWire.encodeLegacy(":party_parrot:", "n1"))
    }

    @Test fun badCustomIsDropped() {
        fun d(json: String) = ReactionWire.decode(enc(json), "nostr.reaction")
        assertNull("http", d("""{"t":"react","e":":a:","n":"1","custom":{"shortcode":"a","url":"http://x.org/a.png"}}"""))
        assertNull("bad shortcode", d("""{"t":"react","e":":a b:","n":"1","custom":{"shortcode":"a b","url":"https://x.org/a.png"}}"""))
        assertNull("e must be :shortcode:", d("""{"t":"react","e":"🔥","n":"1","custom":{"shortcode":"a","url":"https://x.org/a.png"}}"""))
        assertNull("bad set", d("""{"t":"react","e":":a:","n":"1","custom":{"shortcode":"a","url":"https://x.org/a.png","set":"30023:x:y"}}"""))
        assertNull("long url", d("""{"t":"react","e":":a:","n":"1","custom":{"shortcode":"a","url":"https://x.org/${"a".repeat(1100)}"}}"""))
        assertNotNull(d("""{"t":"react","e":":a:","n":"1","custom":{"shortcode":"a","url":"https://x.org/a.png"}}"""))
    }

    @Test fun readsEdufeedAndOldNvReaction() {
        val nip = """{"t":"react","e":"👏","n":"abc"}"""
        assertEquals(ReactionWire.Reaction("👏", "abc"), ReactionWire.decode(enc(nip), "edufeed.call"))
        assertEquals("old sender: no nonce", ReactionWire.Reaction("🔥", null), ReactionWire.decode(enc("""{"e":"🔥"}"""), "nv.reaction"))
        assertEquals("our legacy copy keeps its nonce", ReactionWire.Reaction("👏", "abc"), ReactionWire.decode(enc(nip), "nv.reaction"))
    }

    @Test fun legacyCopySharesTheNonceAndFitsOldReaders() {
        val n = ReactionWire.nonce()
        assertEquals(ReactionWire.NONCE_LEN, n.length)
        val legacy = ReactionWire.encodeLegacy("❤️", n)!!
        assertTrue(legacy.size <= 64)
        assertEquals(n, ReactionWire.decode(legacy, "nv.reaction")!!.nonce)
    }

    @Test fun anythingElseIsDropped() {
        val ok = ReactionWire.encode("🔥", "n")!!
        assertNull("another topic", ReactionWire.decode(ok, "flotilla.chat"))
        assertNull(ReactionWire.decode(ok, null))
        assertNull("unknown t", ReactionWire.decode(enc("""{"t":"raise","e":"🔥","n":"1"}"""), "nostr.reaction"))
        assertNull("no nonce", ReactionWire.decode(enc("""{"t":"react","e":"🔥"}"""), "nostr.reaction"))
        assertNull("nonce over 32", ReactionWire.decode(enc("""{"t":"react","e":"🔥","n":"${"x".repeat(33)}"}"""), "nostr.reaction"))
        assertNull("not an emoji", ReactionWire.decode(enc("""{"t":"react","e":"<img src=x>","n":"1"}"""), "nostr.reaction"))
        assertNull("not JSON", ReactionWire.decode(enc("🔥"), "nostr.reaction"))
        assertNull("not UTF-8", ReactionWire.decode(byteArrayOf(0xff.toByte(), 0xfe.toByte()), "nostr.reaction"))
        assertNull("old topic over 64 bytes", ReactionWire.decode(enc("""{"e":"🔥","pad":"${"x".repeat(60)}"}"""), "nv.reaction"))
        assertEquals("unknown fields ignored", "🔥", ReactionWire.decode(enc("""{"t":"react","e":"🔥","n":"1","x":2}"""), "nostr.reaction")!!.emoji)
    }
}
