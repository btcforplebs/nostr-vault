package com.nostrvault.service.nsitehost

import com.nostrvault.fips.FipsNodePipe
import com.nostrvault.fips.MeshPortRoute
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.fips.client.FipsNodeClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/** The real link to a FIPS Node app that hangs, or that is another app (Tron's review of `2ed060d67`). */
class FipsNodeLinkTest {
    private val npub = "npub1690jjwlmcpj0up5qtacx05sxl86ec5d6tflpyhjxr25hqenl7pls9keeq0"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val session = mockk<FipsNodeClient.Session>(relaxed = true)
    private val client = mockk<FipsNodeClient>()
    private val hold = CountDownLatch(1)

    @Before fun setUp() {
        mockkObject(FipsNodePipe)
        every { FipsNodePipe.isAvailable } returns true
        every { FipsNodePipe.open(any(), any()) } returns 7
        every { FipsNodePipe.isOpen(7) } returns true
        every { FipsNodePipe.unserve(any(), any()) } returns Unit
        every { FipsNodePipe.close(any()) } returns Unit
        val grant = FipsNodeClient.Grant(npub, MeshPortRoute.fipsAddress(npub)!!.hostAddress!!, 40_000..40_100, emptyList())
        every { session.packageName } returns "org.fips.node"
        every { session.attach() } returns FipsNodeClient.Attachment(mockk(relaxed = true), grant)
        every { session.status() } returns """{"ok":"status","read_ms_ago":5}"""
        every { client.find() } returns "org.fips.node"
        every { client.hasPermission() } returns true
        every { client.connect(any()) } answers { firstArg<FipsNodeClient.Listener>().onConnected(session) }
    }

    @After fun tearDown() {
        hold.countDown()
        scope.cancel()
        unmockkObject(FipsNodePipe)
    }

    // With a limit: without the fix it would wait for ever, not fail.
    @Test(timeout = 20_000)
    fun `a FIPS Node that hangs takes no threads from the app, and our ports still shut`() = runBlocking {
        val link = FipsNodeLink(client, scope, askMs = 200)
        assertEquals(NsiteNode.Found.Up(npub, MeshPortRoute.fipsAddress(npub)!!.hostAddress!!, 1), link.find())
        val stuck = AtomicInteger()
        every { session.listen(any()) } answers { stuck.incrementAndGet(); hold.await(); "" }
        // More than the 64 threads of Dispatchers.IO.
        val answers = (1..100).map { async(Dispatchers.Default) { link.listen(12_000 + it) } }.awaitAll()
        assertEquals(setOf(NsiteNode.Listen.None), answers.toSet())
        assertEquals("the app's own work goes on", true, withTimeoutOrNull(3_000) { withContext(Dispatchers.IO) { true } })
        assertEquals(4, stuck.get())

        withTimeoutOrNull(3_000) { link.unserve(12_001); link.close() }
        verify { FipsNodePipe.unserve(7, 12_001) }
        verify { FipsNodePipe.close(7) }
        hold.countDown()
        verify(timeout = 3_000, exactly = 1) { session.close() }
        assertEquals("a call given up on is not made later", 4, stuck.get())
    }

    @Test
    fun `another app in FIPS Node's place is not asked for anything`() = runBlocking {
        every { client.find() } returns "com.example.poser"
        every { client.hasPermission() } returns false
        val link = FipsNodeLink(client, scope)
        assertEquals(NsiteNode.Why.NOT_FIPS_NODE, link.missing())
        assertEquals(NsiteNode.Found.Missing(NsiteNode.Why.NOT_FIPS_NODE), link.find())
        verify(exactly = 0) { client.connect(any()) }
    }

    @Test
    fun `another app that answers the connection instead is refused before it gives an address`() = runBlocking {
        every { session.packageName } returns "com.example.poser"
        assertEquals(NsiteNode.Found.Missing(NsiteNode.Why.NOT_FIPS_NODE), FipsNodeLink(client, scope).find())
        verify(exactly = 0) { session.attach() }
        verify(timeout = 3_000, exactly = 1) { session.close() }
    }
}
