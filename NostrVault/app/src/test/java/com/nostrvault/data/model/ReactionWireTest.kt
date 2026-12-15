package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** NIP-29 AV reactions (nostr-protocol/nips#2583): one reliable data message on nostr.reaction, nothing else. */
class ReactionWireTest {
    private val pk = "a".repeat(64)
    private fun enc(s: String) = s.toByteArray(Charsets.UTF_8)
    private fun d(json: String) = ReactionWire.decode(enc(json), "nostr.reaction")

    @Test fun sendsTheNipPayloadWithNoNonce() {
        assertEquals("nostr.reaction", ReactionWire.TOPIC)
        val bytes = ReactionWire.encode("🔥")!!
        assertEquals("""{"t":"react","e":"🔥"}""", bytes.toString(Charsets.UTF_8))
        assertEquals(ReactionWire.Reaction("🔥"), ReactionWire.decode(bytes, "nostr.reaction"))
        assertNull(ReactionWire.encode("hello"))
    }

    @Test fun customEmojiCarriesItsImage() {
        val c = ReactionWire.Custom("party_parrot", "https://example.org/parrot.gif", "30030:$pk:party")
        val bytes = ReactionWire.encode(":party_parrot:", c)!!
        assertEquals(
            """{"t":"react","e":":party_parrot:","custom":{"shortcode":"party_parrot","url":"https://example.org/parrot.gif","set":"30030:$pk:party"}}""",
            bytes.toString(Charsets.UTF_8),
        )
        val r = ReactionWire.decode(bytes, "nostr.reaction")!!
        assertEquals(":party_parrot:", r.emoji)
        assertEquals(c, r.custom)
    }

    @Test fun badCustomIsDropped() {
        assertNull("http", d("""{"t":"react","e":":a:","custom":{"shortcode":"a","url":"http://x.org/a.png"}}"""))
        assertNull("bad shortcode", d("""{"t":"react","e":":a b:","custom":{"shortcode":"a b","url":"https://x.org/a.png"}}"""))
        assertNull("e must be :shortcode:", d("""{"t":"react","e":"🔥","custom":{"shortcode":"a","url":"https://x.org/a.png"}}"""))
        assertNull("bad set", d("""{"t":"react","e":":a:","custom":{"shortcode":"a","url":"https://x.org/a.png","set":"30023:x:y"}}"""))
        assertNull("long url", d("""{"t":"react","e":":a:","custom":{"shortcode":"a","url":"https://x.org/${"a".repeat(1100)}"}}"""))
        assertNotNull(d("""{"t":"react","e":":a:","custom":{"shortcode":"a","url":"https://x.org/a.png"}}"""))
    }

    /** staab: only Emoji, Emoji_Component, ZWJ and VS16 code points; "1" and "#" fail. */
    @Test fun emojiCodePointRule() {
        for (ok in listOf("❤️", "🔥", "👍🏽", "🇺🇸", "1️⃣", "#️⃣", "👩‍👩‍👧", "🏴󠁧󠁢󠁳󠁣󠁴󠁿", "©️", "🫶")) {
            assertEquals(ok, ok, ReactionWire.emoji(ok))
        }
        for (bad in listOf("1", "#", "*", "a", "1️", "🔥🔥", "🔥 ", "", "é", "→x", "<img src=x>", "‍")) {
            assertEquals(bad, "", ReactionWire.emoji(bad))
        }
        assertEquals("over 32 UTF-16 units", "", ReactionWire.emoji("👩‍👩‍👧".repeat(4)))
    }

    @Test fun onePacketOfAtMostFourKb() {
        val pad = "x".repeat(4096 - """{"t":"react","e":"🔥","p":""}""".toByteArray().size)
        assertNotNull("exactly 4096", d("""{"t":"react","e":"🔥","p":"$pad"}"""))
        assertNull("over 4096", d("""{"t":"react","e":"🔥","p":"${pad}x"}"""))
    }

    @Test fun anythingElseIsDropped() {
        val ok = ReactionWire.encode("🔥")!!
        assertNull("old nv.reaction topic", ReactionWire.decode(ok, "nv.reaction"))
        assertNull("old edufeed.call topic", ReactionWire.decode(ok, "edufeed.call"))
        assertNull("no topic", ReactionWire.decode(ok, null))
        assertNull(ReactionWire.decode(null, "nostr.reaction"))
        assertNull("unknown t", d("""{"t":"raise","e":"🔥"}"""))
        assertNull("no t", d("""{"e":"🔥"}"""))
        assertNull("not an emoji", d("""{"t":"react","e":"<img src=x>"}"""))
        assertNull("digit", d("""{"t":"react","e":"1"}"""))
        assertNull("not JSON", ReactionWire.decode(enc("🔥"), "nostr.reaction"))
        assertNull("not UTF-8", ReactionWire.decode(byteArrayOf(0xff.toByte(), 0xfe.toByte()), "nostr.reaction"))
        assertEquals("unknown fields ignored (an old n too)", "🔥", d("""{"t":"react","e":"🔥","n":"1","x":2}""")!!.emoji)
    }
}
