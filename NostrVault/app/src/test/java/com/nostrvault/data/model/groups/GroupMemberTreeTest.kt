package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Group info's who-invited-whom tree (GroupMemberTree; Apple RelayMemberTreeTests, web group-member-tree.test.mjs). */
class GroupMemberTreeTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)
    private val c = "c".repeat(64)
    private val d = "d".repeat(64)

    private fun npub(hex: String) = Bech32Tlv.encode("npub", ByteArray(32) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() })

    @Test fun reasonReadsNpubsAndHexDropsRoot() {
        assertEquals(emptyList<String>(), GroupMemberTree.invitersFromReason("invited by root"))
        assertEquals(listOf(a, b), GroupMemberTree.invitersFromReason("invited by nostr:${npub(a)}, root, ${npub(b)}, nostr:${npub(a)}"))
        assertEquals(listOf(c), GroupMemberTree.invitersFromReason("Invited by $c"))
        assertEquals(emptyList<String>(), GroupMemberTree.invitersFromReason("banned for spam"))
        assertEquals(emptyList<String>(), GroupMemberTree.invitersFromReason(null))
    }

    @Test fun responseReadsResultErrorIsNull() {
        val m = GroupMemberTree.invitersFromResponse(
            """{"result":[{"pubkey":"${a.uppercase()}","reason":"invited by root"},{"pubkey":"$b","reason":"invited by nostr:${npub(a)}"},{"pubkey":"x"}]}""",
        )
        assertEquals(mapOf(a to emptyList(), b to listOf(a)), m)
        assertNull(GroupMemberTree.invitersFromResponse("""{"error":"unauthorized"}"""))
        assertNull(GroupMemberTree.invitersFromResponse("""{"result":"nope"}"""))
        assertNull(GroupMemberTree.invitersFromResponse("<html>"))
    }

    @Test fun rowsNestUnderFirstShownInviter() {
        val rows = GroupMemberTree.rows(listOf(c, a, b, d), mapOf(b to listOf(a), c to listOf(b), d to listOf("e".repeat(64))))
        assertEquals(listOf(a to 0, b to 1, c to 2, d to 0), rows.map { it.pubkey to it.depth })
        assertEquals(a, rows[1].parent)
        // d's inviter isn't a member: top, but still says who invited them.
        assertEquals("Invited by E", GroupMemberTree.inviterLine(rows[3]) { it.take(1).uppercase() })
        assertEquals("", GroupMemberTree.inviterLine(rows[1]) { it })
    }

    @Test fun loopIsShownFlat() {
        val rows = GroupMemberTree.rows(listOf(a, b), mapOf(a to listOf(b), b to listOf(a)))
        assertEquals(setOf(a, b), rows.map { it.pubkey }.toSet())
        assertEquals(2, rows.size)
    }

    @Test fun managementUrlAndAuthTags() {
        assertEquals("https://gang.example/", GroupMemberTree.managementUrl("wss://Gang.Example"))
        assertEquals("http://127.0.0.1:3391/", GroupMemberTree.managementUrl("ws://127.0.0.1:3391/"))
        assertEquals("https://h.example/sub", GroupMemberTree.managementUrl("wss://h.example/sub/"))
        assertNull(GroupMemberTree.managementUrl("https://h.example"))
        val tags = GroupMemberTree.authTags("https://h.example/")
        assertEquals(listOf("u", "https://h.example/"), tags[0])
        assertEquals(listOf("method", "POST"), tags[1])
        assertEquals("payload", tags[2][0])
        assertEquals(64, tags[2][1].length)
    }
}
