package com.nostrvault.service

import com.nostrvault.relay.RelayStatusBook.SignIn
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

class RelayStatusRecorderTest {
    private val url = "wss://relay.example.com"

    @Before fun setUp() = RelayStatusRecorder.resetForTests()
    @After fun tearDown() = RelayStatusRecorder.resetForTests()

    private fun lines() = RelayStatusRecorder.status(url)?.log?.map { it.text } ?: emptyList()

    @Test
    fun frameTypeReadsOnlyLoggedTypes() {
        assertEquals("NOTICE", RelayStatusRecorder.frameType("[\"NOTICE\",\"hi\"]"))
        assertEquals("OK", RelayStatusRecorder.frameType("[ \"OK\",\"id\",false,\"x\"]"))
        assertEquals("AUTH", RelayStatusRecorder.frameType("[\"AUTH\",\"c\"]"))
        assertNull(RelayStatusRecorder.frameType("[\"EVENT\",\"s\",{}]"))
        assertNull(RelayStatusRecorder.frameType("[\"EOSE\",\"s\"]"))
        assertNull(RelayStatusRecorder.frameType("[\"OKAY\",\"s\"]"))
    }

    @Test
    fun framesLandInTheLog() {
        RelayStatusRecorder.frame(url, "[\"EVENT\",\"s\",{\"id\":\"1\"}]")
        RelayStatusRecorder.frame(url, "[\"EOSE\",\"s\"]")
        assertNull(RelayStatusRecorder.status(url))
        RelayStatusRecorder.frame(url, "[\"NOTICE\",\"rate limited\"]")
        RelayStatusRecorder.frame(url, "[\"CLOSED\",\"s\",\"\"]")
        RelayStatusRecorder.frame(url, "[\"CLOSED\",\"s\",\"auth-required: sign in\"]")
        RelayStatusRecorder.frame(url, "[\"OK\",\"id\",true,\"\"]")
        RelayStatusRecorder.frame(url, "[\"OK\",\"id\",false,\"blocked: not on whitelist\"]")
        RelayStatusRecorder.frame(url, "[\"AUTH\",\"challenge\"]")
        assertEquals(
            listOf(
                "Notice: rate limited",
                "Closed: auth-required: sign in",
                "Post refused: blocked: not on whitelist",
                "Asked to sign in",
            ),
            lines(),
        )
        assertEquals(SignIn.ASKED, RelayStatusRecorder.status(url)!!.signIn)
    }

    @Test
    fun dmReadAuthStepsSetSignIn() {
        RelayStatusRecorder.dmReadAuth(url, DMReadAuth.Step.Sign("c"))
        assertEquals(SignIn.ASKED, RelayStatusRecorder.status(url)!!.signIn)
        RelayStatusRecorder.dmReadAuth(url, DMReadAuth.Step.Resend(emptyList()))
        assertEquals(SignIn.SIGNED_IN, RelayStatusRecorder.status(url)!!.signIn)
        RelayStatusRecorder.dmReadAuth(url, DMReadAuth.Step.GiveUp("AUTH refused: no"))
        val s = RelayStatusRecorder.status(url)!!
        assertEquals(SignIn.REFUSED, s.signIn)
        assertEquals("AUTH refused: no", s.signInDetail)
    }
}
