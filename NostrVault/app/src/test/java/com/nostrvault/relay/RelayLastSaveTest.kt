package com.nostrvault.relay

import com.nostrvault.relay.RelayLastSave.ListKind
import com.nostrvault.ui.screens.settings.RelaysPageModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** One record of the last Save for every screen that saves relay lists. */
class RelayLastSaveTest {
    private var time = 1_000L
    private val last = RelayLastSave { time }
    private fun found(at: Long?, dmAt: Long? = null) =
        RelayDraft.Published(relayListAt = at, dmListAt = dmAt, relayListKnown = true, dmListKnown = true)

    @Test fun `a second screen knows a Save is still with the signer, for that list and account only`() {
        last.began("me", ListKind.RELAYS)
        assertTrue(last.isWaiting("me", ListKind.RELAYS))
        assertFalse(last.isWaiting("me", ListKind.DMS))
        assertFalse(last.isWaiting("other", ListKind.RELAYS))
        last.settled("me", ListKind.RELAYS)
        assertFalse(last.isWaiting("me", ListKind.RELAYS))
        assertFalse("refused: nothing to wait for on the relays", last.isBehind("me", found(1)))
    }

    @Test fun `an answer that never comes doesn't block Save for good`() {
        last.began("me", ListKind.DMS)
        time += RelayLastSave.GIVE_UP_S
        assertFalse(last.isWaiting("me", ListKind.DMS))
    }

    @Test fun `a lookup without the last Save is behind until the relays have it`() {
        last.began("me", ListKind.RELAYS)
        last.signed("me", ListKind.RELAYS, 1_005)
        last.settled("me", ListKind.RELAYS)
        assertTrue(last.isBehind("me", found(900)))
        assertTrue(last.isBehind("me", found(null)))
        assertFalse(last.isBehind("me", found(1_005)))
        assertFalse("another app's newer list", last.isBehind("me", found(1_200)))
        assertFalse(last.isBehind("other", found(900)))
        last.signed("me", ListKind.DMS, 1_006)
        assertTrue(last.isBehind("me", found(1_005, dmAt = 900)))
        // However late: an index relay can hold the older copy for hours.
        time += 86_400
        assertTrue(last.isBehind("me", found(900, dmAt = 1_006)))
        // A later Save that wasn't signed leaves the record alone.
        last.began("me", ListKind.RELAYS)
        last.settled("me", ListKind.RELAYS)
        assertEquals(1_005L, last.signedAt("me", ListKind.RELAYS))
    }

    @Test fun `a lookup that is behind can't be saved from`() {
        val s = RelayDraft.start(RelayMatrix.Lists(emptyList(), emptyList(), emptyList(), emptyList(), emptyList()), RelayLastSave.unsettled(found(900)))
        assertTrue(RelaysPageModel.unchecked(s))
    }
}
