package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The room payload: {"e":emoji} on nv.reaction, at most 64 bytes. Web twin: voice-reactions.js. */
class RoomReactionsTest {
    @Test fun encodeAndDecode() {
        val bytes = RoomReactions.encode("🔥")!!
        assertEquals("""{"e":"🔥"}""", bytes.toString(Charsets.UTF_8))
        assertEquals("🔥", RoomReactions.decode(bytes, "nv.reaction"))
        assertEquals("nv.reaction", RoomReactions.TOPIC)
        assertNull(RoomReactions.encode("hello"))
    }

    @Test fun anythingElseIsDropped() {
        val bytes = RoomReactions.encode("🔥")!!
        assertNull("another topic", RoomReactions.decode(bytes, "flotilla.chat"))
        assertNull(RoomReactions.decode(bytes, null))
        fun enc(s: String) = s.toByteArray(Charsets.UTF_8)
        assertNull("over 64 bytes", RoomReactions.decode(enc("""{"e":"🔥","pad":"${"x".repeat(60)}"}"""), "nv.reaction"))
        assertNull("not an emoji", RoomReactions.decode(enc("""{"e":"<img src=x>"}"""), "nv.reaction"))
        assertNull("not JSON", RoomReactions.decode(enc("🔥"), "nv.reaction"))
        assertNull("not UTF-8", RoomReactions.decode(byteArrayOf(0xff.toByte(), 0xfe.toByte()), "nv.reaction"))
        assertNull("e not a string", RoomReactions.decode(enc("""{"e":7}"""), "nv.reaction"))
    }
}
