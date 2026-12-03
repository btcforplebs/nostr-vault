package com.nostrvault.data.model.groups

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Every group send and join ends in a state you can see (Apple GroupSendTests). */
class GroupSendTest {
    private val id = "6".repeat(64)
    private fun ok(accepted: Boolean, msg: String = "", id: String = this.id) = GroupFrames.Answer.Ok(id, accepted, msg)
    private fun frame(s: String) = Json.parseToJsonElement(s).jsonArray
    private fun failed(r: String) = GroupSend.State.Failed(r)

    @Test fun parsesOkAndClosedFrames() {
        assertEquals(ok(true), GroupFrames.answer(frame("""["OK","${id.uppercase()}",true,""]""")))
        assertEquals(ok(false), GroupFrames.answer(frame("""["OK","$id",false]""")))
        assertEquals(GroupFrames.Answer.Closed("s", "auth-required: x"), GroupFrames.answer(frame("""["CLOSED","s","auth-required: x"]""")))
        assertNull(GroupFrames.answer(frame("""["OK","$id"]""")))
        assertNull(GroupFrames.answer(frame("""["OK","$id","true"]""")))
        assertNull(GroupFrames.answer(frame("""["EVENT","s",{}]""")))
        assertNull(GroupFrames.answer(frame("[]")))
    }

    @Test fun reasonDropsMachinePrefix() {
        assertEquals("You are not a member of this group", GroupFrames.reason("restricted: you are not a member of this group"))
        assertEquals("The relay turned it down.", GroupFrames.reason("  "))
        assertEquals("See https://x.com: nope", GroupFrames.reason("see https://x.com: nope"))
        assertEquals(true, GroupFrames.isAuthRequired("Auth-Required: please"))
    }

    @Test fun sentOnceOnAcceptOtherEventsIgnored() {
        val s = GroupSend(id)
        assertNull(s.record(ok(true, id = "7".repeat(64))))
        assertNull(s.record(GroupFrames.Answer.Closed("x", "")))
        assertEquals(GroupSend.State.Sent, s.record(ok(true)))
        assertNull(s.record(ok(false, "blocked: x")))
        assertNull(s.expire())
        assertEquals(GroupSend.State.Sent, s.state)
    }

    @Test fun authRequiredWaitsForTheResendOnce() {
        val s = GroupSend(id)
        assertNull(s.record(ok(false, "auth-required: sign in")))
        assertEquals(GroupSend.State.Sending, s.state)
        assertEquals(failed("Sign in"), s.record(ok(false, "auth-required: sign in")))
    }

    @Test fun authRequiredWithNobodyResendingIsFinal() {
        assertEquals(failed("Sign in"), GroupSend(id).record(ok(false, "auth-required: sign in"), willResend = false))
    }

    @Test fun duplicateIsSent() {
        assertEquals(GroupSend.State.Sent, GroupSend(id).record(ok(false, "duplicate: have it")))
    }

    @Test fun refusalNoSocketAndTimeoutFail() {
        assertEquals(failed("Not a member"), GroupSend(id).record(ok(false, "restricted: not a member")))
        assertEquals(failed(GroupSend.NO_CONNECTION), GroupSend(id).disconnected())
        assertEquals(failed(GroupSend.TIMED_OUT), GroupSend(id).expire())
    }

    @Test fun joinNeedsOkAndMembership() {
        val j = GroupJoin(id)
        assertEquals(GroupJoin.State.Requested, j.record(ok(true)))
        assertEquals(GroupJoin.State.Joined, j.memberConfirmed())
        assertNull(j.expire())
    }

    @Test fun alreadyAMemberIsJoined() {
        val j = GroupJoin(id)
        assertEquals(GroupJoin.State.Joined, j.record(ok(false, "duplicate: already a member")))
        assertNull(j.expire())
    }

    @Test fun relay29BlockedAlreadyAMemberIsJoined() {
        // relay29 v0.5.1 over khatru, seen on the emulator: no `duplicate:` prefix.
        assertEquals(GroupJoin.State.Joined, GroupJoin(id).record(ok(false, "blocked: already a member")))
        assertEquals(GroupJoin.State.Joined, GroupJoin(id).record(ok(false, "already a member")))
        assertEquals(GroupJoin.State.Failed("Not a member yet"), GroupJoin(id).record(ok(false, "blocked: not a member yet")))
    }

    @Test fun membershipBeforeOkStillJoins() {
        val j = GroupJoin(id)
        assertNull(j.memberConfirmed())
        assertEquals(GroupJoin.State.Joined, j.record(ok(true)))
    }

    @Test fun rejectedJoinShowsReasonAndPendingTimesOut() {
        val a = GroupJoin(id)
        assertEquals(GroupJoin.State.Failed("Invite code required"), a.record(ok(false, "restricted: invite code required")))
        assertNull(a.memberConfirmed())
        val b = GroupJoin(id)
        b.record(ok(true))
        assertEquals(GroupJoin.State.Failed(GroupJoin.PENDING), b.expire())
        assertEquals(GroupJoin.State.Failed(GroupSend.TIMED_OUT), GroupJoin(id).expire())
        assertEquals(GroupJoin.State.Failed(GroupSend.NO_CONNECTION), GroupJoin(id).disconnected())
    }
}
