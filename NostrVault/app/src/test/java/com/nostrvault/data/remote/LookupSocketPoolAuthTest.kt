package com.nostrvault.data.remote

import com.nostrvault.data.remote.WebSocketClient.ConnectionState
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * A post refused with "auth-required:" while the socket signs in (D-O9)
 * waits for the answer to the resend instead of ending as refused.
 */
class LookupSocketPoolAuthTest {
    private class FakeConnection : RelayConnection {
        override val messages = MutableSharedFlow<String>(extraBufferCapacity = 64)
        override val connectionState = MutableStateFlow(ConnectionState.DISCONNECTED)
        var signingIn = false
        override fun connect() { connectionState.value = ConnectionState.CONNECTING }
        override fun send(message: String) = true
        override fun disconnect() { connectionState.value = ConnectionState.DISCONNECTED }
        override fun awaitsAuthRetry(id: String) = signingIn
    }

    private val relay = "wss://paid.example.com"

    private fun TestScope.pool(conn: FakeConnection) = LookupSocketPool(
        scope = backgroundScope,
        connectionFactory = { conn },
        clock = { testScheduler.currentTime },
    )

    @Test
    fun `refused post waits for the resend while signing in`() = runTest {
        val conn = FakeConnection().apply { signingIn = true }
        val pool = pool(conn)
        val result = async { pool.publish(relay, "ev1", """{"id":"ev1"}""", 15_000) }
        runCurrent()
        conn.connectionState.value = ConnectionState.CONNECTED
        runCurrent()
        conn.messages.emit("""["OK","ev1",false,"auth-required: members only"]""")
        runCurrent()
        assertFalse(result.isCompleted)
        conn.signingIn = false
        conn.messages.emit("""["OK","ev1",true,""]""")
        assertEquals(true to "", result.await())
    }

    @Test
    fun `refused post keeps the relay's words when the sign-in never answers`() = runTest {
        val conn = FakeConnection().apply { signingIn = true }
        val pool = pool(conn)
        val result = async { pool.publish(relay, "ev1", """{"id":"ev1"}""", 15_000) }
        runCurrent()
        conn.connectionState.value = ConnectionState.CONNECTED
        runCurrent()
        conn.messages.emit("""["OK","ev1",false,"auth-required: members only"]""")
        advanceTimeBy(15_000 + LookupSocketPool.AUTH_HOLD_MS + 1_000)
        assertEquals(false to "auth-required: members only", result.await())
    }

    /**
     * Amber or a bunker taking longer than the post's 10 s to sign the
     * 22242: the post is held while the socket still signs in, and the
     * resend's OK counts (Tom's audit, RESEARCH/NV_NIP42_AUTH_REQUIRED_2026_12_07.md Q3).
     */
    @Test
    fun `slow signer past the post timeout still lands the post`() = runTest {
        val conn = FakeConnection().apply { signingIn = true }
        val pool = pool(conn)
        val result = async { pool.publish(relay, "ev1", """{"id":"ev1"}""", 10_000) }
        runCurrent()
        conn.connectionState.value = ConnectionState.CONNECTED
        runCurrent()
        conn.messages.emit("""["OK","ev1",false,"auth-required: members only"]""")
        advanceTimeBy(30_000)
        runCurrent()
        assertFalse(result.isCompleted)
        conn.signingIn = false
        conn.messages.emit("""["OK","ev1",true,""]""")
        runCurrent()
        assertEquals(true to "", result.await())
    }

    @Test
    fun `post is not held past its timeout when no sign-in is under way`() = runTest {
        val conn = FakeConnection()
        val pool = pool(conn)
        val result = async { pool.publish(relay, "ev1", """{"id":"ev1"}""", 10_000) }
        runCurrent()
        conn.connectionState.value = ConnectionState.CONNECTED
        advanceTimeBy(10_001)
        runCurrent()
        assertEquals(false to "it didn't answer", result.await())
        assertEquals(10_001L, testScheduler.currentTime)
    }

    @Test
    fun `refused post ends at once when nobody signs in`() = runTest {
        val conn = FakeConnection()
        val pool = pool(conn)
        val result = async { pool.publish(relay, "ev1", """{"id":"ev1"}""", 15_000) }
        runCurrent()
        conn.connectionState.value = ConnectionState.CONNECTED
        runCurrent()
        conn.messages.emit("""["OK","ev1",false,"auth-required: members only"]""")
        runCurrent()
        assertEquals(false to "auth-required: members only", result.await())
    }
}
