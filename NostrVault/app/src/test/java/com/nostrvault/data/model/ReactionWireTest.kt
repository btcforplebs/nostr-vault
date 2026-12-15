package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** NIP-29 AV reactions (nostr-protocol/nips#2583): one reliable data message on nostr.reaction, payload plain emoji or one https URL. */
class ReactionWireTest {
    private fun enc(s: String) = s.toByteArray(Charsets.UTF_8)
    private fun d(json: String) = ReactionWire.decode(enc(json), "nostr.reaction")

    @Test fun sendsPlainEmojiNoJson() {
        assertEquals("nostr.reaction", ReactionWire.TOPIC)
        val bytes = ReactionWire.encode("🔥")!!
        assertEquals("🔥", bytes.toString(Charsets.UTF_8))
        assertEquals(ReactionWire.Reaction("🔥"), ReactionWire.decode(bytes, "nostr.reaction"))
        assertNull(ReactionWire.encode("hello"))
    }

    @Test fun customEmojiIsJustItsUrl() {
        val bytes = ReactionWire.encode(":party_parrot:", "https://example.org/emoji/party_parrot.gif")!!
        assertEquals("https://example.org/emoji/party_parrot.gif", bytes.toString(Charsets.UTF_8))
        val r = ReactionWire.decode(bytes, "nostr.reaction")!!
        assertEquals("https://example.org/emoji/party_parrot.gif", r.image)
        assertEquals(":party_parrot:", r.emoji)
        assertEquals(":emoji:", d("https://example.org/")!!.emoji)
        assertNull("http", ReactionWire.encode(":a:", "http://x.org/a.png"))
    }

    @Test fun badUrlIsDropped() {
        assertNull("http", d("http://x.org/a.png"))
        assertNull("long url", d("https://x.org/${"a".repeat(1100)}"))
        assertNull("space", d("https://x.org/a b.png"))
        assertNull("two urls", d("https://x.org/a.png https://x.org/b.png"))
        assertNull("newline", d("https://x.org/a.png\n"))
        assertNull("no host", d("https:///a.png"))
        assertNull("user info", d("https://me@x.org/a.png"))
        assertNotNull(d("https://x.org/a.png"))
        assertNotNull("public IP", d("https://93.184.216.34/a.png"))
        assertNotNull("public IPv6", d("https://[2606:4700::1111]/a.png"))
    }

    /** The outside-web rule: never make every receiver fetch from its own device or LAN. */
    @Test fun insideHostsAreDropped() {
        for (h in listOf(
            "localhost", "a.localhost", "printer.local", "intranet", "127.0.0.1", "10.0.0.5", "192.168.4.1",
            "172.16.0.1", "169.254.1.1", "0.0.0.0", "224.0.0.1", "127.1", "2130706433", "0x7f.0.0.1",
            "999.1.1.1", "[::1]", "[fc00::1]", "[fe80::1]", "[::ffff:127.0.0.1]", "[::ffff:192.168.0.1]",
        )) {
            assertNull(h, d("https://$h/a.png"))
            assertNull(h, ReactionWire.imageUrl("https://$h/a.png"))
        }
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
        val big = "x".repeat(5000).toByteArray()
        assertNull("over 4096", ReactionWire.decode(big, "nostr.reaction"))
        assertNull("long url never encodes", ReactionWire.encode(":a:", "https://x.org/${"a".repeat(5000)}"))
    }

    @Test fun anythingElseIsDropped() {
        val ok = ReactionWire.encode("🔥")!!
        assertNull("old nv.reaction topic", ReactionWire.decode(ok, "nv.reaction"))
        assertNull("old edufeed.call topic", ReactionWire.decode(ok, "edufeed.call"))
        assertNull("no topic", ReactionWire.decode(ok, null))
        assertNull(ReactionWire.decode(null, "nostr.reaction"))
        assertNull("old JSON payload", d("""{"t":"react","e":"🔥"}"""))
        assertNull("shortcode", d(":parrot:"))
        assertNull("markup", d("<img src=x>"))
        assertNull("digit", d("1"))
        assertNull("emoji with space", d("🔥 "))
        assertNull("text", d("hello"))
        assertNull("empty", d(""))
        assertNull("not UTF-8", ReactionWire.decode(byteArrayOf(0xff.toByte(), 0xfe.toByte()), "nostr.reaction"))
    }
}
