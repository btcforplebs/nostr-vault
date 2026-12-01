package com.nostrvault.service.calls

import com.nostrvault.ui.screens.calls.CallWords
import org.junit.Assert.assertEquals
import org.junit.Test

class CallWordsTest {
    private val ended = { r: EndReason, d: String? -> CallState.Ended(CALL, ALICE, CallType.VOICE, r, d) }

    @Test fun `status line per state, same words as web`() {
        assertEquals("Calling…", CallWords.status(CallState.Offering(CALL, ALICE, CallType.VOICE), 0, null))
        assertEquals("Connecting…", CallWords.status(CallState.Connecting(CALL, ALICE, CallType.VOICE, true), 0, null))
        assertEquals("1:05", CallWords.status(CallState.Connected(CALL, ALICE, CallType.VOICE, true), 65_400, 0))
        assertEquals("Call ended", CallWords.status(ended(EndReason.PEER_HANGUP, null), 0, null))
        assertEquals("Busy", CallWords.status(ended(EndReason.PEER_BUSY, null), 0, null))
    }

    @Test fun `a failed connect shows its reason`() {
        assertEquals(CallStateMachine.CONNECT_TIMEOUT_DETAIL, CallWords.ended(ended(EndReason.CONNECT_FAILED, CallStateMachine.CONNECT_TIMEOUT_DETAIL)))
        assertEquals("Connection lost.", CallWords.ended(ended(EndReason.CONNECTION_LOST, null)))
    }

    @Test fun `which view shows`() {
        assertEquals(CallWords.View.NONE, CallWords.view(CallState.Idle, false))
        assertEquals(CallWords.View.INCOMING, CallWords.view(CallState.Incoming(CALL, ALICE, CallType.VOICE, ""), true))
        assertEquals(CallWords.View.BAR, CallWords.view(CallState.Connected(CALL, ALICE, CallType.VOICE, true), true))
        assertEquals(CallWords.View.SCREEN, CallWords.view(ended(EndReason.HANGUP, null), true))
    }

    @Test fun `setting choices`() {
        assertEquals("1 min", CallWords.seconds(60))
        assertEquals("45 s", CallWords.seconds(45))
    }
}
