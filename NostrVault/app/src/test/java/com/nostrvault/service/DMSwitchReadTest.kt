package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient.ConnectionState
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.VerifiedEvents
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkAll
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList

/** After an account switch its older messages load too, not only the last week's, and never another account's. */
@OptIn(ExperimentalCoroutinesApi::class)
class DMSwitchReadTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)
    private val bob = "d".repeat(64)
    private val url = "wss://relay.example"
    private val late = "wss://late.example"
    private val now = System.currentTimeMillis() / 1000
    private val day = 24 * 60 * 60L
    private val main = java.util.concurrent.Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val active = MutableStateFlow(a)
    private val dmLists = MutableStateFlow(mapOf(a to listOf(url), b to listOf(url)))
    private val held = CopyOnWriteArrayList<JsonObject>()
    /** The account whose requests get no answer. */
    @Volatile private var silentFor: String? = null
    private val asked = CopyOnWriteArrayList<String>()
    private lateinit var dir: File
    private lateinit var service: DMService

    /** Answers a REQ with the messages [held] for the account it names. */
    private inner class FakeRelay(private val at: String) : RelayConnection {
        override val messages = MutableSharedFlow<String>(extraBufferCapacity = 10_000)
        override val connectionState = MutableStateFlow(ConnectionState.DISCONNECTED)
        override fun connect() { connectionState.value = ConnectionState.CONNECTED }
        override fun disconnect() { connectionState.value = ConnectionState.DISCONNECTED }
        override fun send(message: String): Boolean {
            val frame = Json.parseToJsonElement(message).jsonArray
            if (frame[0].jsonPrimitive.content != "REQ") return true
            val f = frame[2].jsonObject
            val person = f["#p"]?.jsonArray?.single()?.jsonPrimitive?.content
            asked += "$at ${person ?: "sent"}"
            if (person != null && person == silentFor) return true
            fun num(k: String) = f[k]?.jsonPrimitive?.long
            val kind = f["kinds"]!!.jsonArray[0].jsonPrimitive.content
            held.filter {
                val t = it["created_at"]!!.jsonPrimitive.long
                it["at"]!!.jsonPrimitive.content == at && it["kind"]!!.jsonPrimitive.content == kind &&
                    it["tags"]!!.jsonArray[0].jsonArray[1].jsonPrimitive.content == person &&
                    t >= (num("since") ?: 0) && t <= (num("until") ?: Long.MAX_VALUE)
            }.forEach { messages.tryEmit("""["EVENT",${frame[1]},$it]""") }
            messages.tryEmit("""["EOSE",${frame[1]}]""")
            return true
        }
    }

    private fun hold(n: Int, to: String, daysAgo: Int, at: String = url) {
        held += Json.parseToJsonElement(
            """{"id":"${n.toString(16).padStart(64, '0')}","pubkey":"$bob","kind":4,"created_at":${now - daysAgo * day - 60},"content":"m$n","tags":[["p","$to"]],"sig":"f","at":"$at"}""",
        ).jsonObject
    }

    @Before fun setUp() {
        Dispatchers.setMain(main)
        dir = Files.createTempDirectory("dm-switch-read").toFile()
        mockkObject(CredentialStore, VerifiedEvents, NIP04Service)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        every { VerifiedEvents.verify(any<JsonObject>(), any()) } returns true
        every { NIP04Service.decrypt(any(), any(), any()) } answers { firstArg() }
        val config = HavenConfig(
            ownerNpub = "npub1owner", ownerHexKey = "c".repeat(64), relayPort = 1, appSupportDir = dir.absolutePath,
            dmRelays = emptyList(),
        )
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns MutableStateFlow(config)
        every { configStore.accountSwitches } returns emptyFlow()
        every { configStore.activeAccountHexPubkey } returns active
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns configStore
        every { nostr.activeHexPubkey } answers { active.value }
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.dmRelayLists } returns dmLists
        coEvery { nostr.fetchNewestReplaceable(any(), any(), any(), any()) } returns null
        service = DMService(configStore, CredentialStore, nostr, mockk(relaxed = true), stubFeedService())
            .also { it.dialDmRelay = { to, _ -> FakeRelay(to) } }
    }

    @After fun tearDown() {
        service.scope.cancel()
        unmockkAll()
        Dispatchers.resetMain()
        main.close()
        dir.deleteRecursively()
    }

    private suspend fun open() {
        withContext(main) { service.startListening() }
        service.fetchFromExternalRelays()
    }

    private suspend fun switchTo(account: String) {
        active.value = account
        withContext(main) { service.switchAccount() }
    }

    private fun texts() = service.conversations.value.flatMap { it.messages }.map { it.content }.toSet()
    private suspend fun waitFor(ms: Long = 5_000, check: () -> Boolean) = withTimeoutOrNull(ms) { while (!check()) delay(20); true } ?: false

    @Test fun `the new account's older messages load by themselves`() = runBlocking {
        hold(1, a, daysAgo = 40)
        hold(2, b, daysAgo = 40)
        hold(3, b, daysAgo = 900)
        open()
        assertTrue(waitFor { texts() == setOf("m1") })
        switchTo(b)
        waitFor { texts() == setOf("m2", "m3") }
        assertEquals(setOf("m2", "m3"), texts())
        switchTo(a)
        waitFor { texts() == setOf("m1") }
        assertEquals(setOf("m1"), texts())
    }

    @Test fun `a switch away and quickly back still reads the older ones`() = runBlocking {
        hold(1, a, daysAgo = 40)
        silentFor = a
        open()
        assertTrue(waitFor { asked.any { it.endsWith(a) } })
        // The first read of this account still waits for the relay when it comes back.
        switchTo(b)
        silentFor = null
        switchTo(a)
        waitFor { texts() == setOf("m1") }
        assertEquals(setOf("m1"), texts())
    }

    @Test fun `a message relay found after the switch is read then`() = runBlocking {
        hold(1, b, daysAgo = 40, at = late)
        open()
        switchTo(b)
        assertTrue(waitFor { asked.any { it == "$url $b" } })
        dmLists.value = dmLists.value + (b to listOf(url, late))
        waitFor { texts() == setOf("m1") }
        assertEquals(setOf("m1"), texts())
    }

    @Test fun `what the last account was still reading stays out of the new one`() = runBlocking {
        (1..300).forEach { hold(it, a, daysAgo = 10 + it) }
        hold(1_000, b, daysAgo = 40)
        open()
        assertTrue(waitFor { texts().isNotEmpty() })
        switchTo(b)
        waitFor { "m1000" in texts() }
        delay(500)
        assertEquals(setOf("m1000"), texts())
        service.writeCacheNow()
        assertEquals(1, Regex("\"m\\d+\"").findAll(File(dir, "dm_cache_$b.json").readText()).count())
    }
}
