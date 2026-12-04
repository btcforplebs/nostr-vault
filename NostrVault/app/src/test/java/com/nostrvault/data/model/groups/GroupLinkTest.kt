package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The /g/ and nostrvault:// group links, and reading a pasted invite back (one-tap Join part 1). */
class GroupLinkTest {
    private val ref = GroupRef("wss://gang.nostrvault.app", "abc123def456")
    private val key = "a".repeat(64)

    @Test fun naddrRoundTripsThroughGroupRefWithRelayAndKind() {
        val n = GroupLink.naddr(ref, key)
        assertTrue(n.startsWith("naddr1"))
        assertEquals(ref, GroupRef.parse(n).refOrNull())
        assertEquals(ref, GroupRef.parse(GroupLink.naddr(ref)).refOrNull())
        // The author TLV is the relay's key, only when it is one.
        val payload = Bech32Tlv.decode(n, "naddr")!!
        assertTrue(payload.size > Bech32Tlv.decode(GroupLink.naddr(ref, "nothex"), "naddr")!!.size)
    }

    @Test fun loopbackTestRelayKeepsItsScheme() {
        val local = GroupRef("ws://127.0.0.1:3334", "t1")
        assertEquals(local, GroupRef.parse(GroupLink.naddr(local), allowLoopbackWs = true).refOrNull())
    }

    @Test fun shareTextLeadsWithHttpsThenAppLinkThenAddressThenCode() {
        val lines = GroupLink.shareText("Gang", ref, key, "k7m2p9x4qa").lines()
        assertEquals("Join “Gang” on Nostr Vault:", lines[0])
        assertEquals("https://nostrvault.app/g/${GroupLink.naddr(ref, key)}?code=k7m2p9x4qa", lines[1])
        assertEquals("nostrvault://group?ref=${GroupLink.naddr(ref, key)}&code=k7m2p9x4qa", lines[2])
        assertEquals("gang.nostrvault.app'abc123def456", lines[3])
        assertEquals("Invite code: k7m2p9x4qa", lines[4])
        // Share group (any member): no code at all. Key unknown: host'id, encoded, never an author-less naddr.
        val plain = GroupLink.shareText("Gang", ref).lines()
        assertEquals(4, plain.size)
        assertTrue(plain.none { it.contains("code") })
        assertEquals("https://nostrvault.app/g/gang.nostrvault.app%27abc123def456", plain[1])
        assertEquals("nostrvault://group?ref=gang.nostrvault.app%27abc123def456", plain[2])
        assertEquals("gang.nostrvault.app'abc123def456", GroupLink.linkRef(ref, "nothex"))
    }

    @Test fun webLinkParsesOnlyOurHostAndPath() {
        val n = GroupLink.naddr(ref)
        assertEquals(GroupLink.Invite(n, null), GroupLink.fromWebLink("https://nostrvault.app/g/$n"))
        assertEquals(GroupLink.Invite(n, "x1"), GroupLink.fromWebLink("http://www.nostrvault.app/g/$n/?code=x1#top"))
        assertNull(GroupLink.fromWebLink("https://nostrvault.app.evil.com/g/$n"))
        assertNull(GroupLink.fromWebLink("https://nostrvault.app/p/$n"))
        assertNull(GroupLink.fromWebLink("https://nostrvault.app/g/$n/more"))
        val id = GroupLink.Invite("gang.nostrvault.app'abc123def456", null)
        assertEquals(id, GroupLink.fromWebLink("https://nostrvault.app/g/gang.nostrvault.app%27abc123def456"))
        assertEquals(id, GroupLink.fromWebLink("https://nostrvault.app/g/gang.nostrvault.app'abc123def456"))
        assertNull(GroupLink.fromWebLink("https://nostrvault.app/g/not%20a%20group"))
        // Both shapes round-trip into the same group.
        assertEquals(ref, GroupRef.parse(GroupLink.fromWebLink(GroupLink.webLink(ref))!!.ref).refOrNull())
        assertEquals(ref, GroupRef.parse(GroupLink.fromWebLink(GroupLink.webLink(ref, key))!!.ref).refOrNull())
        // A code that isn't one (spaces, too long) is dropped, not trusted.
        assertNull(GroupLink.fromWebLink("https://nostrvault.app/g/$n?code=${"x".repeat(65)}")?.code)
    }

    @Test fun pastedMultiLineInvitesGiveTheGroupAndCode() {
        val n = GroupLink.naddr(ref, key)
        // This app's own invite.
        assertEquals(GroupLink.Invite(n, "k7m2p9x4qa"), GroupLink.parseInvite(GroupLink.shareText("Gang", ref, key, "k7m2p9x4qa")))
        // The older Android invite: app link with host'id, blank line, "Group:", "Invite code:".
        val old = "Join “Gang” on Nostr Vault:\nnostrvault://group?ref=gang.nostrvault.app%27abc123def456&code=k7\n\nGroup: gang.nostrvault.app'abc123def456\nInvite code: k7"
        assertEquals(GroupLink.Invite("gang.nostrvault.app'abc123def456", "k7"), GroupLink.parseInvite(old))
        // Only an address line and a code line (an invite with its links cut off).
        assertEquals(GroupLink.Invite("gang.nostrvault.app'abc123def456", "zz9"),
            GroupLink.parseInvite("Hey!\ngang.nostrvault.app'abc123def456\nInvite code: zz9"))
        // One line on its own.
        assertEquals(GroupLink.Invite(n, null), GroupLink.parseInvite("nostr:$n"))
        assertNull(GroupLink.parseInvite("just some words\nand more"))
        assertNull(GroupLink.parseInvite("wss://relay.example.com"))
    }
}
