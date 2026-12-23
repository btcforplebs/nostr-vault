package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A group link in a post opens the group's preview (GroupPostLinks; Apple GroupLinkTap, web postGroupLink). */
class GroupPostLinksTest {
    private val ref = (GroupRef.parse("wss://groups.example'abc123") as GroupRef.Parsed.Ok).ref
    private val naddr = GroupLink.naddr(ref, "f".repeat(64))

    @Test fun everyShapeIsAGroupLink() {
        assertEquals(naddr, GroupPostLinks.invite("https://nostrvault.app/g/$naddr")?.ref)
        assertEquals("CODE1", GroupPostLinks.invite("https://nostrvault.app/g/$naddr?code=CODE1")?.code)
        assertEquals(naddr, GroupPostLinks.invite("nostrvault://group?ref=$naddr")?.ref)
        assertEquals(naddr, GroupPostLinks.invite("nostr:$naddr")?.ref)
        assertEquals("Group groups.example'abc123", GroupPostLinks.label(GroupPostLinks.invite("nostr:$naddr")!!))
    }

    @Test fun otherLinksAreNot() {
        assertNull(GroupPostLinks.invite("https://example.com/g/$naddr"))
        assertNull(GroupPostLinks.invite("https://nostrvault.app/p/npub1xyz"))
        // An article's naddr (kind 30023) is not a group.
        val article = Bech32Tlv.encode("naddr", byteArrayOf(0, 1, 'x'.code.toByte(), 3, 4, 0, 0, 0x75, 0x47))
        assertFalse(GroupPostLinks.isGroupNaddr(article))
        assertNull(GroupPostLinks.invite("nostr:$article"))
        assertTrue(GroupPostLinks.isGroupNaddr(naddr))
    }

    @Test fun inTextFindsEachGroupOnce() {
        val text = "Come in: https://nostrvault.app/g/$naddr. Or nostrvault://group?ref=$naddr, or nostr:$naddr and https://x.com"
        val found = GroupPostLinks.inText(text)
        assertEquals(1, found.size)
        assertEquals("https://nostrvault.app/g/$naddr", found[0].first)
    }

    @Test fun inTextKeepsSeveralGroupsInOrder() {
        val (a, b, c) = listOf("one", "two", "three").map {
            GroupLink.naddr((GroupRef.parse("wss://groups.example'$it") as GroupRef.Parsed.Ok).ref, "f".repeat(64))
        }
        val text = "https://nostrvault.app/g/$b, https://x.com nostr:$a\nnostrvault://group?ref=$b (https://nostrvault.app/g/$c?code=C3)."
        assertEquals(
            listOf("https://nostrvault.app/g/$b" to b, "nostr:$a" to a, "https://nostrvault.app/g/$c?code=C3" to c),
            GroupPostLinks.inText(text).map { (link, invite) -> link to invite.ref },
        )
    }
}
