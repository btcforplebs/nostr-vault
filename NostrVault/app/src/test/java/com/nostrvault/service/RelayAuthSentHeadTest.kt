package com.nostrvault.service

import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * LAUNCH-4: [RelayAuthState.sent] reads only a REQ's or CLOSE's sub id, never
 * the filters (a feed REQ lists every followed author and was parsed whole on
 * main). The kept frame still goes out again after the sign-in.
 */
class RelayAuthSentHeadTest {
    private fun frame(text: String) = Json.parseToJsonElement(text) as JsonArray
    private val yes = { true }

    /** Refuses [subId] for sign-in, signs in, and gives what the OK resends. */
    private fun RelayAuthState.resendAfterSignIn(subId: String): RelayAuthState.Step {
        receive(frame("""["AUTH","ch"]"""), yes)
        receive(frame("""["CLOSED",${Json.encodeToString(String.serializer(), subId)},"auth-required: sign in"]"""), yes)
        authSent("auth1")
        return receive(frame("""["OK","auth1",true,""]"""), yes)
    }

    @Test
    fun `a REQ is kept by its sub id without reading its filters`() {
        val s = RelayAuthState()
        // Only the head is valid JSON: a whole-frame parse drops this frame.
        val req = """["REQ","feed-following",{"authors":["aa","bb" """
        s.sent(req)
        assertEquals(RelayAuthState.Step.Resend(listOf(req)), s.resendAfterSignIn("feed-following"))
    }

    @Test
    fun `a sub id with escapes and spaces reads like JSON`() {
        val s = RelayAuthState()
        val req = """["REQ", "a\"b\\cA",{"kinds":[1]}]"""
        s.sent(req)
        assertEquals(RelayAuthState.Step.Resend(listOf(req)), s.resendAfterSignIn("a\"b\\cA"))
    }

    @Test
    fun `CLOSE forgets the REQ, and EVENTs are still kept by id`() {
        val s = RelayAuthState()
        s.sent("""["REQ","gone",{"kinds":[1]}]""")
        s.sent("""["CLOSE","gone"]""")
        val post = """["EVENT",{"id":"ev1","kind":1,"content":"hi"}]"""
        s.sent(post)
        assertEquals(RelayAuthState.Step.Resend(listOf(post)), s.resendAfterSignIn("ev1"))
    }

    @Test
    fun `a head that is not a string reads as nothing`() {
        assertNull(RelayAuthState.secondString("""["REQ",5,{}]"""))
        assertNull(RelayAuthState.secondString("""["REQ","open"""))
        assertNull(RelayAuthState.secondString("""["REQ""""))
        assertEquals("x", RelayAuthState.secondString("""["CLOSE","x"]"""))
    }
}
