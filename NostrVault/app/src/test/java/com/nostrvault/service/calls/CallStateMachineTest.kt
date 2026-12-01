package com.nostrvault.service.calls

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** NIP-AC (#2301) state machine table S1-S29, R1-R7, B1-B12, plus Logen's rules (26ee9eed). */
class CallStateMachineTest {
    private var settings = CallSettings()
    private var m = CallStateMachine(ME) { settings }
    private fun fresh() { m = CallStateMachine(ME) { settings } }
    private val follows = setOf(ALICE, CAROL)

    private fun on(s: NipAcSignal, now: Long = NOW, blocked: Set<String> = emptySet(), f: Set<String> = follows) =
        m.onSignal(s, now, f, blocked)

    private fun List<CallEffect>.sends() = filterIsInstance<CallEffect.Send>()
    private fun List<CallEffect>.releases() = count { it == CallEffect.Release }

    private fun ringing(): List<CallEffect> = on(sig(NipAcKind.OFFER, content = "offer-sdp"))
    private fun offering() = m.initiate(CALL, ALICE, CallType.VOICE, SDP_WITH_CANDIDATES)
    private fun connectingAsCaller() { offering(); on(sig(NipAcKind.ANSWER, content = "answer")) }
    private fun connected() { connectingAsCaller(); m.onPeerConnected() }

    // ── Incoming ─────────────────────────────────────────────────────────────

    @Test fun `S1 offer from a followed user rings`() {
        val fx = ringing()
        assertTrue(m.state is CallState.Incoming)
        assertTrue(CallEffect.StartRinging in fx)
        assertTrue(fx.contains(CallEffect.StartTimer(CallTimer.RING, CALL, 60_000)))
        assertTrue(fx.sends().isEmpty())
    }

    @Test fun `S2 offer from someone you don't follow is dropped and nothing is sent`() {
        val fx = on(sig(NipAcKind.OFFER), f = emptySet())
        assertEquals(CallState.Idle, m.state)
        assertTrue(fx.isEmpty())
    }

    @Test fun `offer from a blocked person is dropped even if followed`() {
        assertTrue(on(sig(NipAcKind.OFFER), blocked = setOf(ALICE)).isEmpty())
        assertEquals(CallState.Idle, m.state)
    }

    @Test fun `S3 accept moves to connecting and tells our other devices`() {
        ringing()
        val fx = m.accept("answer-sdp")
        assertTrue(m.state is CallState.Connecting)
        val answer = fx.sends().single()
        assertEquals(ALICE, answer.to)
        assertEquals(NipAcKind.ANSWER, answer.kind)
        assertTrue("signed once, wrapped to us too", answer.alsoToSelf)
        assertTrue(CallEffect.StopRinging in fx)
    }

    @Test fun `S4 S5 connected then peer hangs up, released once`() {
        connected()
        assertTrue(m.state is CallState.Connected)
        val fx = on(sig(NipAcKind.HANGUP))
        assertEquals(EndReason.PEER_HANGUP, (m.state as CallState.Ended).reason)
        assertEquals(1, fx.releases())
    }

    @Test fun `S6 ended resets to idle after the timer`() {
        connected(); on(sig(NipAcKind.HANGUP))
        m.onTimer(CallTimer.RESET, CALL)
        assertEquals(CallState.Idle, m.state)
    }

    // ── Outgoing ─────────────────────────────────────────────────────────────

    @Test fun `S7 initiate sends an offer with no candidates in it`() {
        val fx = offering()
        assertTrue(m.state is CallState.Offering)
        val offer = fx.sends().single()
        assertEquals(NipAcKind.OFFER, offer.kind)
        assertEquals(CallType.VOICE, offer.callType)
        assertFalse(offer.content.contains("a=candidate"))
        assertFalse(offer.content.contains("192.168"))
        assertTrue(CallEffect.StartRingback in fx)
    }

    @Test fun `S8 answer moves to connecting and applies it`() {
        offering()
        val fx = on(sig(NipAcKind.ANSWER, content = "answer"))
        assertTrue(m.state is CallState.Connecting)
        assertTrue(CallEffect.ApplyRemoteAnswer("answer") in fx)
        assertTrue(CallEffect.StopRingback in fx)
    }

    @Test fun `S9 reject while ringing tells caller and our devices`() {
        ringing()
        val fx = m.reject()
        assertEquals(EndReason.REJECTED, (m.state as CallState.Ended).reason)
        val r = fx.sends().single()
        assertEquals(ALICE, r.to); assertEquals(NipAcKind.REJECT, r.kind); assertTrue(r.alsoToSelf)
        assertEquals(1, fx.releases())
    }

    @Test fun `S10 peer rejects, and busy is told apart`() {
        offering()
        on(sig(NipAcKind.REJECT))
        assertEquals(EndReason.PEER_REJECTED, (m.state as CallState.Ended).reason)
        m.reset()
        m.initiate("other", ALICE, CallType.VOICE, "sdp")
        on(sig(NipAcKind.REJECT, callId = "other", content = "busy"))
        assertEquals(EndReason.PEER_BUSY, (m.state as CallState.Ended).reason)
    }

    @Test fun `S11 busy auto-reject keeps the current call, once per call`() {
        connected()
        val fx = on(sig(NipAcKind.OFFER, from = CAROL, callId = "c2"))
        assertTrue(m.state is CallState.Connected)
        val busy = fx.sends().single()
        assertEquals(NipAcKind.REJECT, busy.kind)
        assertEquals(CAROL, busy.to)
        assertEquals("busy", busy.content)
        assertTrue(on(sig(NipAcKind.OFFER, from = CAROL, callId = "c2")).isEmpty())
    }

    @Test fun `S12 stale signal is ignored, and the window is the setting`() {
        assertTrue(on(sig(NipAcKind.OFFER, at = NOW - 21)).isEmpty())
        assertEquals(CallState.Idle, m.state)
        settings = CallSettings(staleSeconds = 30)
        on(sig(NipAcKind.OFFER, at = NOW - 25))
        assertTrue(m.state is CallState.Incoming)
    }

    @Test fun `far-future signal is ignored`() {
        assertTrue(on(sig(NipAcKind.OFFER, at = NOW + 600)).isEmpty())
    }

    @Test fun `S13 duplicate event id is ignored`() {
        val s = sig(NipAcKind.OFFER)
        on(s); m.reject(); m.reset()
        assertTrue(on(s).isEmpty())
        assertEquals(CallState.Idle, m.state)
    }

    @Test fun `S14 S15 self ICE and self hangup echoes are ignored`() {
        connected()
        assertTrue(on(sig(NipAcKind.ICE, from = ME, content = NipAcEvent.candidateContent(cand("8.8.4.4", "srflx")))).isEmpty())
        assertTrue(on(sig(NipAcKind.HANGUP, from = ME, to = listOf(ALICE))).isEmpty())
        assertTrue(m.state is CallState.Connected)
    }

    @Test fun `S16 self answer while ringing is answered elsewhere`() {
        ringing()
        val fx = on(sig(NipAcKind.ANSWER, from = ME))
        assertEquals(EndReason.ANSWERED_ELSEWHERE, (m.state as CallState.Ended).reason)
        assertEquals(1, fx.releases())
        assertTrue(fx.sends().isEmpty())
    }

    @Test fun `self answer signed once with the caller in p is answered elsewhere (web, Apple form)`() {
        ringing()
        on(sig(NipAcKind.ANSWER, from = ME, to = listOf(ALICE)))
        assertEquals(EndReason.ANSWERED_ELSEWHERE, (m.state as CallState.Ended).reason)
    }

    @Test fun `a re-sent offer for a call that ended here never rings again`() {
        ringing(); m.reject(); m.onTimer(CallTimer.RESET, CALL)
        assertTrue(on(sig(NipAcKind.OFFER)).isEmpty())
        assertEquals(CallState.Idle, m.state)
    }

    @Test fun `self reject while ringing is rejected elsewhere`() {
        ringing()
        on(sig(NipAcKind.REJECT, from = ME))
        assertEquals(EndReason.REJECTED_ELSEWHERE, (m.state as CallState.Ended).reason)
    }

    @Test fun `S17 self answer while offering is ignored`() {
        offering()
        assertTrue(on(sig(NipAcKind.ANSWER, from = ME, to = listOf(ALICE))).isEmpty())
        assertTrue(m.state is CallState.Offering)
    }

    @Test fun `S18 S19 S20 hangup from each active state sends hangup and releases once`() {
        offering()
        var fx = m.hangup()
        assertEquals(NipAcKind.HANGUP, fx.sends().single().kind); assertEquals(1, fx.releases())
        m.reset(); connectingAsCaller()
        fx = m.hangup()
        assertEquals(EndReason.HANGUP, (m.state as CallState.Ended).reason); assertEquals(1, fx.releases())
        m.reset(); connected()
        fx = m.hangup()
        assertEquals(EndReason.HANGUP, (m.state as CallState.Ended).reason); assertEquals(1, fx.releases())
    }

    @Test fun `S21 hangup from idle is a no-op`() {
        assertTrue(m.hangup().isEmpty())
        assertEquals(CallState.Idle, m.state)
    }

    @Test fun `S23 S24 wrong call-id is ignored`() {
        offering()
        assertTrue(on(sig(NipAcKind.ANSWER, callId = "wrong")).isEmpty())
        assertTrue(m.state is CallState.Offering)
        m.reset(); connected()
        assertTrue(on(sig(NipAcKind.HANGUP, callId = "wrong")).isEmpty())
        assertTrue(m.state is CallState.Connected)
    }

    @Test fun `answer from a third person is ignored`() {
        offering()
        assertTrue(on(sig(NipAcKind.ANSWER, from = CAROL)).isEmpty())
        assertTrue(m.state is CallState.Offering)
    }

    @Test fun `S25 ICE in connecting is forwarded`() {
        connectingAsCaller()
        val c = cand("8.8.4.4", "srflx")
        assertEquals(listOf(CallEffect.AddRemoteCandidate(c)), on(sig(NipAcKind.ICE, content = NipAcEvent.candidateContent(c))))
    }

    @Test fun `S27 reset from an active call releases`() {
        connected()
        assertEquals(listOf(CallEffect.Release), m.reset())
        assertEquals(CallState.Idle, m.state)
    }

    @Test fun `S28 video type is kept through the states`() {
        on(sig(NipAcKind.OFFER, type = CallType.VIDEO))
        assertEquals(CallType.VIDEO, m.state.type)
        m.accept("a"); assertEquals(CallType.VIDEO, m.state.type)
        m.onPeerConnected(); assertEquals(CallType.VIDEO, m.state.type)
    }

    @Test fun `S29 caller cancels while ringing`() {
        ringing()
        on(sig(NipAcKind.HANGUP))
        assertEquals(EndReason.PEER_HANGUP, (m.state as CallState.Ended).reason)
    }

    @Test fun `group offers are not joined`() {
        assertTrue(on(sig(NipAcKind.OFFER, to = listOf(ME, CAROL))).isEmpty())
        assertEquals(CallState.Idle, m.state)
    }

    // ── Timeouts and failures ────────────────────────────────────────────────

    @Test fun `ring timeout is the setting - caller hangs up, callee sends nothing`() {
        settings = CallSettings(ringSeconds = 30)
        val fx = offering()
        assertTrue(fx.contains(CallEffect.StartTimer(CallTimer.RING, CALL, 30_000)))
        val end = m.onTimer(CallTimer.RING, CALL)
        assertEquals(EndReason.NO_ANSWER, (m.state as CallState.Ended).reason)
        assertEquals(NipAcKind.HANGUP, end.sends().single().kind)
        fresh(); ringing()
        val missed = m.onTimer(CallTimer.RING, CALL)
        assertEquals(EndReason.MISSED, (m.state as CallState.Ended).reason)
        assertTrue(missed.sends().isEmpty())
        assertEquals(1, missed.releases())
    }

    @Test fun `a failed connect ends with a reason and tells the peer`() {
        connectingAsCaller()
        val fx = m.onTimer(CallTimer.CONNECT, CALL)
        val ended = m.state as CallState.Ended
        assertEquals(EndReason.CONNECT_FAILED, ended.reason)
        assertEquals(CallStateMachine.CONNECT_TIMEOUT_DETAIL, ended.detail)
        assertEquals(NipAcKind.HANGUP, fx.sends().single().kind)
        assertEquals(1, fx.releases())
    }

    @Test fun `losing a connected call ends as connection lost`() {
        connected()
        m.onConnectFailed("ICE failed")
        assertEquals(EndReason.CONNECTION_LOST, (m.state as CallState.Ended).reason)
    }

    @Test fun `failure while ringing rejects so the caller stops at once`() {
        ringing()
        val fx = m.onConnectFailed("no mic")
        assertEquals(NipAcKind.REJECT, fx.sends().single().kind)
        assertEquals(EndReason.ERROR, (m.state as CallState.Ended).reason)
    }

    @Test fun `a timer from an older call does nothing`() {
        offering()
        assertTrue(m.onTimer(CallTimer.RING, "old").isEmpty())
        assertTrue(m.state is CallState.Offering)
    }

    // ── No candidate before Accept ───────────────────────────────────────────

    @Test fun `caller holds its candidates until the answer, then sends only public ones`() {
        offering()
        assertTrue(m.onLocalCandidate(cand("8.8.4.4", "srflx", raddr = "192.168.1.20")).isEmpty())
        assertTrue(m.onLocalCandidate(cand("192.168.1.20", "host")).isEmpty())
        val fx = on(sig(NipAcKind.ANSWER, content = "answer"))
        val ice = fx.sends().filter { it.kind == NipAcKind.ICE }
        assertEquals(1, ice.size)
        assertFalse(ice.single().content.contains("192.168"))
        // Answer is applied before the held candidates go out.
        assertTrue(fx.indexOf(CallEffect.ApplyRemoteAnswer("answer")) < fx.indexOf(ice.single()))
    }

    @Test fun `caller's held candidates are dropped when the callee never answers`() {
        offering()
        m.onLocalCandidate(cand("8.8.4.4", "srflx"))
        val fx = on(sig(NipAcKind.REJECT))
        assertTrue(fx.sends().none { it.kind == NipAcKind.ICE })
    }

    @Test fun `no candidate is sent while ringing or idle`() {
        assertTrue(m.onLocalCandidate(cand("8.8.4.4", "srflx")).isEmpty())
        ringing()
        assertTrue(m.onLocalCandidate(cand("8.8.4.4", "srflx")).isEmpty())
    }

    @Test fun `after accept, LAN candidates still never leave`() {
        ringing(); m.accept("a")
        assertTrue(m.onLocalCandidate(cand("10.0.0.2", "host")).isEmpty())
        assertEquals(NipAcKind.ICE, m.onLocalCandidate(cand("8.8.4.4", "srflx")).sends().single().kind)
    }

    @Test fun `accept answer leaves with no candidates`() {
        ringing()
        val answer = m.accept(SDP_WITH_CANDIDATES).sends().first()
        assertFalse(answer.content.contains("a=candidate"))
        assertFalse(answer.content.contains("192.168"))
    }

    // ── ICE buffering B1-B12 ─────────────────────────────────────────────────

    private fun iceFrom(from: String, addr: String, callId: String = CALL) =
        sig(NipAcKind.ICE, from = from, callId = callId, content = NipAcEvent.candidateContent(cand(addr, "srflx")))

    @Test fun `B1 B3 B8 B11 candidates before the offer and while ringing reach the connection after accept`() {
        on(iceFrom(ALICE, "8.8.4.1")) // before the offer arrived
        ringing()
        on(iceFrom(ALICE, "8.8.4.2")) // while ringing
        val fx = m.accept("a")
        val added = fx.filterIsInstance<CallEffect.AddRemoteCandidate>().map { it.candidate.candidate }
        assertEquals(2, added.size)
        assertTrue(added[0].contains("8.8.4.1") && added[1].contains("8.8.4.2"))
    }

    @Test fun `B5 caller buffers candidates until the answer is applied`() {
        offering()
        on(iceFrom(ALICE, "8.8.4.3"))
        val fx = on(sig(NipAcKind.ANSWER, content = "ans"))
        val apply = fx.indexOf(CallEffect.ApplyRemoteAnswer("ans"))
        val add = fx.indexOfFirst { it is CallEffect.AddRemoteCandidate }
        assertTrue(apply in 0 until add)
    }

    @Test fun `B9 B10 buffers are per peer, and one session drains only its own`() {
        on(iceFrom(CAROL, "8.8.4.9", callId = "carol-call"))
        on(iceFrom(ALICE, "8.8.4.1"))
        ringing()
        val fx = m.accept("a")
        val added = fx.filterIsInstance<CallEffect.AddRemoteCandidate>()
        assertEquals(1, added.size)
        assertTrue(added.single().candidate.candidate.contains("8.8.4.1"))
    }

    @Test fun `ICE from a third person in a call is not forwarded`() {
        connected()
        assertTrue(on(iceFrom(CAROL, "8.8.4.9")).isEmpty())
    }

    // ── Renegotiation R1-R7 ──────────────────────────────────────────────────

    @Test fun `R1 R2 renegotiate in connecting or connected is forwarded`() {
        connectingAsCaller()
        assertEquals(listOf(CallEffect.Renegotiate("re")), on(sig(NipAcKind.RENEGOTIATE, content = "re")))
        m.onPeerConnected()
        assertEquals(listOf(CallEffect.Renegotiate("re2")), on(sig(NipAcKind.RENEGOTIATE, content = "re2")))
    }

    @Test fun `R3 R4 renegotiate in idle or with a wrong call-id is ignored`() {
        assertTrue(on(sig(NipAcKind.RENEGOTIATE, content = "re")).isEmpty())
        connected()
        assertTrue(on(sig(NipAcKind.RENEGOTIATE, callId = "x", content = "re")).isEmpty())
    }

    @Test fun `R5 R7 our renegotiation answer is a 25051 with the same call-id`() {
        connected()
        val s = m.renegotiationAnswer("ans").sends().single()
        assertEquals(NipAcKind.ANSWER, s.kind)
        assertEquals(CALL, s.callId)
        val r = m.renegotiate("offer").sends().single()
        assertEquals(NipAcKind.RENEGOTIATE, r.kind)
        assertEquals(CALL, r.callId)
    }

    @Test fun `answer to our renegotiation is applied while connected`() {
        connected()
        assertEquals(listOf(CallEffect.ApplyRemoteAnswer("x")), on(sig(NipAcKind.ANSWER, content = "x")))
    }

    // ── Every end releases exactly once ──────────────────────────────────────

    @Test fun `every way to end a call emits exactly one release`() {
        val ends: List<Pair<String, () -> List<CallEffect>>> = listOf(
            "reject" to { ringing(); m.reject() },
            "missed" to { ringing(); m.onTimer(CallTimer.RING, CALL) },
            "elsewhere" to { ringing(); on(sig(NipAcKind.ANSWER, from = ME)) },
            "caller cancel" to { ringing(); on(sig(NipAcKind.HANGUP)) },
            "no answer" to { offering(); m.onTimer(CallTimer.RING, CALL) },
            "peer reject" to { offering(); on(sig(NipAcKind.REJECT)) },
            "hangup connecting" to { connectingAsCaller(); m.hangup() },
            "connect timeout" to { connectingAsCaller(); m.onTimer(CallTimer.CONNECT, CALL) },
            "peer hangup" to { connected(); on(sig(NipAcKind.HANGUP)) },
            "lost" to { connected(); m.onConnectFailed("x") },
        )
        for ((name, run) in ends) {
            fresh()
            val fx = run()
            assertEquals(name, 1, fx.releases())
            assertTrue(name, m.state is CallState.Ended)
            // Nothing after the end releases again.
            assertEquals(name, 0, m.hangup().releases() + m.onConnectFailed("again").releases())
        }
    }
}
