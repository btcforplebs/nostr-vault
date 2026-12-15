package com.nostrvault.data.model

import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** NIP-29 AV reactions (nostr-protocol/nips#2583): one text stream on nostr.reaction, nothing else. */
class ReactionWireTest {
    private val pk = "a".repeat(64)

    @Test fun sendsTheNipPayloadWithNoNonce() {
        assertEquals("nostr.reaction", ReactionWire.TOPIC)
        val text = ReactionWire.encode("🔥")!!
        assertEquals("""{"t":"react","e":"🔥"}""", text)
        assertEquals(ReactionWire.Reaction("🔥"), ReactionWire.decodeText(text))
        assertNull(ReactionWire.encode("hello"))
    }

    @Test fun customEmojiCarriesItsImage() {
        val c = ReactionWire.Custom("party_parrot", "https://example.org/parrot.gif", "30030:$pk:party")
        val text = ReactionWire.encode(":party_parrot:", c)!!
        assertEquals(
            """{"t":"react","e":":party_parrot:","custom":{"shortcode":"party_parrot","url":"https://example.org/parrot.gif","set":"30030:$pk:party"}}""",
            text,
        )
        val r = ReactionWire.decodeText(text)!!
        assertEquals(":party_parrot:", r.emoji)
        assertEquals(c, r.custom)
    }

    @Test fun badCustomIsDropped() {
        fun d(json: String) = ReactionWire.decodeText(json)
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

    @Test fun streamsArePastFourKbDropped() = runBlocking {
        assertEquals("""{"t":"react","e":"🔥"}""", ReactionWire.readCapped(flowOf("""{"t":"react",""", """"e":"🔥"}""")))
        assertNull("announced over 4096", ReactionWire.readCapped(flowOf("{}"), announced = 4097L))
        val big = "x".repeat(4000)
        assertNull("stops reading past 4096", ReactionWire.readCapped(flow { emit(big); emit(big); error("read past the cap") }))
        assertNotNull("exactly 4096", ReactionWire.readCapped(flowOf("x".repeat(4096))))
        assertNull("decode refuses over 4096 too", ReactionWire.decodeText("""{"t":"react","e":"🔥","p":"${"x".repeat(4100)}"}"""))
    }

    @Test fun anythingElseIsDropped() {
        assertNull(ReactionWire.decodeText(null))
        assertNull("unknown t", ReactionWire.decodeText("""{"t":"raise","e":"🔥"}"""))
        assertNull("no t", ReactionWire.decodeText("""{"e":"🔥"}"""))
        assertNull("not an emoji", ReactionWire.decodeText("""{"t":"react","e":"<img src=x>"}"""))
        assertNull("digit", ReactionWire.decodeText("""{"t":"react","e":"1"}"""))
        assertNull("not JSON", ReactionWire.decodeText("🔥"))
        assertEquals("unknown fields ignored (an old n too)", "🔥", ReactionWire.decodeText("""{"t":"react","e":"🔥","n":"1","x":2}""")!!.emoji)
    }
}
