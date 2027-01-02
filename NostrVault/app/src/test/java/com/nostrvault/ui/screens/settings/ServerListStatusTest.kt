package com.nostrvault.ui.screens.settings

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NostrService
import com.nostrvault.service.ServerListRelays
import com.nostrvault.service.publishServerListImpl
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/** Media Servers says "published" only when the list went out. */
@OptIn(ExperimentalCoroutinesApi::class)
class ServerListStatusTest {

    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    private val config = MutableStateFlow(HavenConfig(blossomMirrors = listOf("https://one.example")))
    private val store = mockk<ConfigStore>(relaxed = true) {
        every { config } returns this@ServerListStatusTest.config
        every { update(any()) } answers {
            this@ServerListStatusTest.config.value = firstArg<(HavenConfig) -> HavenConfig>()(this@ServerListStatusTest.config.value)
        }
    }

    @Test fun `published is said once the list went out, and a refusal says why`() {
        lateinit var refused: (String) -> Unit
        lateinit var posted: () -> Unit
        val nostr = mockk<NostrService>(relaxed = true) {
            every { serverLists } returns MutableStateFlow(emptyMap())
            every { publishServerList(any(), any(), any(), any(), any()) } answers { refused = secondArg(); posted = thirdArg() }
        }
        val vm = BlossomSettingsViewModel(store, nostr, mockk(relaxed = true), mockk(relaxed = true))
        vm.addSuggested("https://two.example")
        vm.save()
        assertEquals("Publishing your server list…", vm.publishStatus.value)
        refused("It wasn't signed. Try again.")
        assertEquals("Not published. It wasn't signed. Try again.", vm.publishStatus.value)
        posted()
        assertEquals("Server list published", vm.publishStatus.value)
    }

    @Test fun `only removing the last server asks for an empty list`() {
        val asked = mutableListOf<Pair<Collection<String>, Boolean>>()
        val nostr = mockk<NostrService>(relaxed = true) {
            every { serverLists } returns MutableStateFlow(emptyMap())
            every { publishServerList(any(), any(), any(), any(), any()) } answers { asked += arg<Collection<String>>(3) to arg<Boolean>(4) }
        }
        val vm = BlossomSettingsViewModel(store, nostr, mockk(relaxed = true), mockk(relaxed = true))
        vm.addSuggested("https://two.example"); vm.save()
        vm.removeMirror("https://one.example"); vm.save()
        vm.removeMirror("https://two.example"); vm.save()
        assertEquals(
            listOf(emptyList<String>() to false, listOf("https://one.example") to false, listOf("https://two.example") to true),
            asked.map { it.first.toList() to it.second },
        )
    }

    @Test fun `with no server and none removed the public list stays`() {
        config.value = HavenConfig(blossomMirrors = emptyList())
        val nostr = mockk<NostrService>(relaxed = true) { every { configStore } returns store }
        var why: String? = null
        nostr.publishServerListImpl(onRefused = { why = it })
        assertEquals(ServerListRelays.NOTHING_TO_LIST, why)
    }
}
