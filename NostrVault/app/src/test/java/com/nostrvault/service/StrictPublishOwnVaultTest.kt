package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.PickedOnlyMark
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient.ConnectionState
import com.nostrvault.relay.DesktopVault
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.screens.ComposeRelaysTarget
import com.nostrvault.ui.screens.feed.relays.RelaysFeedPosted
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * A post for chosen relays, down to the address each socket dials: the
 * owner's own Vaults get it marked store-only, so they don't send it on to
 * public relays; every other relay gets its plain address.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class StrictPublishOwnVaultTest {
    /** A relay that takes, or refuses, whatever it is sent. */
    private class Relay(private val accepts: Boolean) : RelayConnection {
        override val messages = MutableSharedFlow<String>(replay = 8, extraBufferCapacity = 64)
        override val connectionState = MutableStateFlow(ConnectionState.DISCONNECTED)
        override fun connect() { connectionState.value = ConnectionState.CONNECTED }
        override fun send(message: String): Boolean {
            if (message.startsWith("[\"EVENT\"")) messages.tryEmit("""["OK","$ID",$accepts,"${if (accepts) "" else "blocked"}"]""")
            return true
        }
        override fun disconnect() { connectionState.value = ConnectionState.DISCONNECTED }
    }

    private val dialled = java.util.Collections.synchronizedSet(mutableSetOf<String>())
    private var accepts = true
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val event = NostrEvent(ID, "f".repeat(64), 1_793_000_000, 1, PickedOnlyMark.tags(emptyList()), "gm", "s")
    private val config = HavenConfig(
        ownerNpub = "npub1owner",
        desktopVaults = listOf(DesktopVault(id = "a", httpsURL = "https://mac.example.com", order = 0)),
    )

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        use(config)
        every { nostr.lookupPool } returns LookupSocketPool(scope, connectionFactory = { url -> dialled += url; Relay(accepts) })
    }

    @After fun tearDown() {
        scope.cancel()
        Dispatchers.resetMain()
    }

    private fun use(c: HavenConfig) {
        val store = mockk<ConfigStore>(relaxed = true)
        every { store.config } returns MutableStateFlow(c)
        every { nostr.configStore } returns store
    }

    private fun send(vararg relays: String) = runBlocking { nostr.publishOnlyTo(event, relays.toList(), 3_000) }

    @Test fun thisPhonesVaultIsAskedToKeepThePost() {
        val answers = send("ws://127.0.0.1:3355", "ws://localhost:3355")
        assertEquals(setOf("ws://127.0.0.1:3355?pulled=1", "ws://localhost:3355?pulled=1"), dialled)
        assertTrue("its OK counts", answers.all { it.accepted })
        assertEquals(listOf("ws://127.0.0.1:3355", "ws://localhost:3355"), answers.map { it.url })
    }

    @Test fun aDesktopVaultIsAskedToKeepThePost() {
        send("wss://mac.example.com", "wss://mac.example.com:443", "wss://mac.example.com/inbox")
        assertEquals(
            setOf("wss://mac.example.com?pulled=1", "wss://mac.example.com:443?pulled=1", "wss://mac.example.com/inbox?pulled=1"),
            dialled,
        )
    }

    @Test fun everyOtherRelayGetsItsPlainAddress() {
        val others = setOf(
            "ws://127.0.0.1:4869", "wss://one.example", "wss://one.example:3355",
            "wss://mac.example.com:8443", "wss://mac.example.com.evil.example", "wss://sub.mac.example.com",
        )
        send(*others.toTypedArray())
        assertEquals(others, dialled)
    }

    @Test fun theVaultsPortIsTheOneInSettings() {
        use(config.copy(relayPort = 4444))
        send("ws://127.0.0.1:4444", "ws://127.0.0.1:3355")
        assertEquals(setOf("ws://127.0.0.1:4444?pulled=1", "ws://127.0.0.1:3355"), dialled)
    }

    @Test fun onionAndMeshAddressesAreStillRefused() {
        val answers = send("wss://x.onion", "ws://npub1x.fips:3355")
        assertTrue(dialled.isEmpty())
        assertTrue(answers.none { it.accepted })
    }

    /** The mark is for the socket: the Relays feed gets the address as it was chosen. */
    @Test fun theRelaysFeedNeverSeesTheMark() {
        mockkObject(RelaysFeedPosted)
        try {
            var sent = 0
            val note = mockk<FeedNote>(relaxed = true)
            ComposeRelaysTarget.send(nostr, event, listOf("ws://127.0.0.1:3355/"), note, {}, { sent++ }, {})
            verify(exactly = 1, timeout = 3_000) { RelaysFeedPosted.accepted(note, listOf("ws://127.0.0.1:3355")) }
            assertEquals(setOf("ws://127.0.0.1:3355?pulled=1"), dialled)
            assertEquals(1, sent)
        } finally {
            unmockkObject(RelaysFeedPosted)
        }
    }

    /** ... and so does the message when nothing took it. */
    @Test fun theFailureMessageNeverShowsTheMark() {
        accepts = false
        val failed = java.util.concurrent.LinkedBlockingQueue<String>()
        ComposeRelaysTarget.send(nostr, event, listOf("ws://127.0.0.1:3355"), mockk(relaxed = true), {}, {}, { failed += it })
        assertEquals("None of the picked relays took it. 127.0.0.1: blocked", failed.poll(3, java.util.concurrent.TimeUnit.SECONDS))
        assertEquals(setOf("ws://127.0.0.1:3355?pulled=1"), dialled)
    }

    private companion object { val ID = "e".repeat(64) }
}
