package com.nostrvault.service.calls

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class CallSessionTest {

    private class FakeMedia : CallMediaPort {
        override var listener: CallMediaPort.Listener? = null
        var releases = 0
        var failOffer = false
        val added = mutableListOf<IceCandidate>()
        var answerApplied: String? = null
        override suspend fun createOffer(callId: String, peer: String, type: CallType): String {
            if (failOffer) throw IllegalStateException("Microphone permission is off.")
            return SDP_WITH_CANDIDATES
        }
        override suspend fun acceptOffer(callId: String, peer: String, type: CallType, offerSdp: String) = SDP_WITH_CANDIDATES
        override suspend fun applyAnswer(sdp: String) { answerApplied = sdp }
        override suspend fun addRemoteCandidate(candidate: IceCandidate) { added += candidate }
        override suspend fun answerRenegotiation(offerSdp: String) = "re-answer"
        override fun release() { releases++ }
    }

    private class FakeAlerts : CallAlerts {
        var ringing = false
        var releases = 0
        val states = mutableListOf<String>()
        override fun onState(state: CallState) { states += state::class.simpleName!! }
        override fun startRinging(state: CallState.Incoming) { ringing = true }
        override fun stopRinging() { ringing = false }
        override fun release() { releases++; ringing = false }
    }

    private val sent = mutableListOf<CallEffect.Send>()
    private val media = FakeMedia()
    private val alerts = FakeAlerts()
    private var deliver = true

    private fun TestScope.session() = CallSession(
        self = ME,
        scope = backgroundScope,
        settings = { CallSettings() },
        sender = { s, _ -> sent += s; deliver },
        media = media,
        alerts = alerts,
        follows = { setOf(ALICE) },
        blocked = { emptySet() },
        nowS = { NOW },
        log = {},
    )

    @Test fun `caller flow - no candidate before the answer, hangup releases everything once`() = runTest {
        val s = session()
        assertNull(s.call(ALICE, CallType.VOICE))
        runCurrent()
        assertEquals(NipAcKind.OFFER, sent.single().kind)
        media.listener!!.onLocalCandidate(cand("8.8.4.4", "srflx", raddr = "192.168.1.2"))
        runCurrent()
        assertEquals(1, sent.size) // held
        s.onSignal(sig(NipAcKind.ANSWER, callId = s.state.value.callId!!, content = "ans"))
        runCurrent()
        assertEquals("ans", media.answerApplied)
        assertEquals(listOf(NipAcKind.OFFER, NipAcKind.ICE), sent.map { it.kind })
        media.listener!!.onConnected(); runCurrent()
        assertTrue(s.state.value is CallState.Connected)
        s.hangup(); runCurrent()
        assertEquals(NipAcKind.HANGUP, sent.last().kind)
        assertEquals(1, media.releases); assertEquals(1, alerts.releases)
        // The foreground service follows the call: it hears every state, in order.
        assertEquals(listOf("Offering", "Connecting", "Connected", "Ended"), alerts.states)
        advanceTimeBy(CallSettings.ENDED_SHOW_MS + 10); runCurrent()
        assertEquals(CallState.Idle, s.state.value)
    }

    @Test fun `callee flow - rings, accept answers with buffered ICE applied`() = runTest {
        val s = session()
        s.onSignal(sig(NipAcKind.ICE, content = NipAcEvent.candidateContent(cand("8.8.4.1", "srflx"))))
        s.onSignal(sig(NipAcKind.OFFER, content = "offer"))
        assertTrue(alerts.ringing)
        assertTrue(sent.isEmpty())
        s.accept(); runCurrent()
        assertTrue(!alerts.ringing)
        assertEquals(listOf(ALICE), sent.map { it.to })
        assertTrue(sent.single().alsoToSelf)
        assertEquals(1, media.added.size)
    }

    @Test fun `ring timeout ends a missed call and releases`() = runTest {
        val s = session()
        s.onSignal(sig(NipAcKind.OFFER))
        advanceTimeBy(60_001); runCurrent()
        assertEquals(EndReason.MISSED, (s.state.value as CallState.Ended).reason)
        assertEquals(1, alerts.releases); assertEquals(1, media.releases)
        assertTrue(sent.isEmpty())
    }

    @Test fun `connect timeout ends with a reason`() = runTest {
        val s = session()
        s.call(ALICE, CallType.VOICE)
        s.onSignal(sig(NipAcKind.ANSWER, callId = s.state.value.callId!!, content = "ans"))
        advanceTimeBy(CallSettings.CONNECT_TIMEOUT_MS + 1); runCurrent()
        val e = s.state.value as CallState.Ended
        assertEquals(EndReason.CONNECT_FAILED, e.reason)
        assertEquals(CallStateMachine.CONNECT_TIMEOUT_DETAIL, e.detail)
        assertEquals(1, media.releases)
    }

    @Test fun `an offer no relay took ends the call with a reason`() = runTest {
        deliver = false
        val s = session()
        s.call(ALICE, CallType.VOICE)
        runCurrent()
        val e = s.state.value as CallState.Ended
        assertEquals(EndReason.ERROR, e.reason)
        assertEquals(CallSession.NOT_SENT, e.detail)
        assertEquals(1, media.releases)
    }

    @Test fun `media that can't start returns why and releases`() = runTest {
        media.failOffer = true
        val s = session()
        assertEquals("Microphone permission is off.", s.call(ALICE, CallType.VOICE))
        assertEquals(1, media.releases)
        assertEquals(CallState.Idle, s.state.value)
        assertTrue(sent.isEmpty())
    }

    @Test fun `closing the session mid-call hangs up and releases`() = runTest {
        val s = session()
        s.call(ALICE, CallType.VOICE)
        s.close(); runCurrent()
        assertEquals(NipAcKind.HANGUP, sent.last().kind)
        assertEquals(1, media.releases)
        assertEquals("Calls are off for this account.", s.call(ALICE, CallType.VOICE))
    }
}
