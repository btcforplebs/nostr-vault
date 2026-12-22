package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test

/**
 * nostr-vault #3939 (Tron review of #3944, should-fix): which key a relay-list Save hands the signer. An added
 * account's list is signed by that account (forceOwner = false), the owner's page still forces the owner, and a
 * signed event by any other key is never posted.
 */
class RelayListPublishSignerTest {

    private val ownerHex = "a".repeat(64)
    private val addedHex = "b".repeat(64)

    @Test fun `a Save on the owner's page forces the owner's key, whichever account is active`() {
        assertEquals(true, RelayListPublish.forceOwnerFor(ownerHex, ownerHex, ownerHex))
        assertEquals(true, RelayListPublish.forceOwnerFor(ownerHex, ownerHex, addedHex))
    }

    @Test fun `a Save on an added account signs with that account's own key`() {
        assertEquals(false, RelayListPublish.forceOwnerFor(addedHex, ownerHex, addedHex))
        assertEquals(false, RelayListPublish.forceOwnerFor(addedHex.uppercase(), ownerHex, addedHex))
    }

    @Test fun `an added account's Save after a switch is never signed`() {
        assertNull(RelayListPublish.forceOwnerFor(addedHex, ownerHex, ownerHex))
        assertNull(RelayListPublish.forceOwnerFor("", ownerHex, ownerHex))
    }

    @Test fun `only an event the account itself signed goes out`() {
        val mine = NostrEvent(id = "1", pubkey = addedHex, createdAt = 1, kind = 10002, tags = emptyList(), content = "", sig = "s")
        assertSame(mine, RelayListPublish.signedBy(addedHex, mine))
        assertNull(RelayListPublish.signedBy(addedHex, null))
        val ex = assertThrows(IllegalStateException::class.java) { RelayListPublish.signedBy(ownerHex, mine) }
        assertEquals(RelayListPublish.ACCOUNT_CHANGED, ex.message)
    }
}
