package com.nostrvault.service

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A group send, join or leave that showed as failed must not go out later
 * when a sign-in is accepted (Tron's must-fix on Apple #2940, groups D2):
 * [RelayAuthState.forget] takes it out of the resend list.
 */
class RelayAuthForgetTest {
    private val join = """["EVENT",{"id":"join1","kind":9021,"content":""}]"""
    private val chat = """["EVENT",{"id":"chat1","kind":9,"content":"hi"}]"""
    private fun arr(s: String) = Json.parseToJsonElement(s) as JsonArray

    @Test
    fun `bunker - refused event, then Sign in now, does not resend a forgotten event`() {
        val st = RelayAuthState()
        st.receive(arr("""["AUTH","c"]""")) { false }
        st.sent(join)
        assertEquals(RelayAuthState.Step.None, st.receive(arr("""["OK","join1",false,"auth-required: sign in"]""")) { false })
        assertFalse("nobody signs by themselves: the join fails now", st.awaitsRetry("join1") { false })
        st.forget("join1")
        assertEquals(RelayAuthState.Step.Sign("c"), st.signManually())
        st.authSent("a")
        assertEquals(RelayAuthState.Step.Resend(emptyList()), st.receive(arr("""["OK","a",true,""]""")) { false })
        assertTrue(st.isAccepted)
    }

    @Test
    fun `key in app - deadline passes while signing, the late accept does not resend it`() {
        val st = RelayAuthState()
        st.sent(join)
        st.receive(arr("""["AUTH","c"]""")) { true }.let { assertEquals(RelayAuthState.Step.Sign("c"), it) }
        assertEquals(RelayAuthState.Step.None, st.receive(arr("""["OK","join1",false,"auth-required: x"]""")) { true })
        assertTrue(st.awaitsRetry("join1") { true })
        st.forget("join1")
        assertFalse(st.awaitsRetry("join1") { true })
        st.authSent("a")
        assertEquals(RelayAuthState.Step.Resend(emptyList()), st.receive(arr("""["OK","a",true,""]""")) { true })
    }

    @Test
    fun `forget is per id - the other refused event still goes out`() {
        val st = RelayAuthState()
        st.sent(join)
        st.sent(chat)
        st.receive(arr("""["OK","join1",false,"auth-required: x"]""")) { true }
        st.receive(arr("""["OK","chat1",false,"auth-required: x"]""")) { true }
        st.forget("join1")
        assertEquals(RelayAuthState.Step.Sign("c"), st.receive(arr("""["AUTH","c"]""")) { true })
        st.authSent("a")
        assertEquals(RelayAuthState.Step.Resend(listOf(chat)), st.receive(arr("""["OK","a",true,""]""")) { true })
    }

    @Test
    fun `without forget the refused event is resent (the bug forget closes)`() {
        val st = RelayAuthState()
        st.receive(arr("""["AUTH","c"]""")) { false }
        st.sent(join)
        st.receive(arr("""["OK","join1",false,"auth-required: sign in"]""")) { false }
        st.signManually()
        st.authSent("a")
        assertEquals(RelayAuthState.Step.Resend(listOf(join)), st.receive(arr("""["OK","a",true,""]""")) { false })
    }
}
