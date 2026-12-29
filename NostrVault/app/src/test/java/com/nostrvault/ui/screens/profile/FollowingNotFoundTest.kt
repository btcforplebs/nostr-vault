package com.nostrvault.ui.screens.profile

import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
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

/** Someone's Following tab: loading and "couldn't find it" are not "Not following anyone yet". */
@OptIn(ExperimentalCoroutinesApi::class)
class FollowingNotFoundTest {
    private val me = "a".repeat(64)
    private val them = "b".repeat(64)

    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    @Test fun itSaysLoadingThenNotFoundAndTryAgainAsksAgain() {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me)
        every { config.config } returns MutableStateFlow(HavenConfig())
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns config
        every { nostr.profiles } returns MutableStateFlow(emptyMap())
        every { nostr.outboxRelays } returns MutableStateFlow(emptyMap())
        every { nostr._outboxRelays } returns MutableStateFlow(emptyMap())
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        val feed = mockk<FeedService>(relaxed = true)
        every { feed.followedPubkeys } returns MutableStateFlow(emptyList())
        every { feed.extendedNetworkPubkeys } returns MutableStateFlow(emptyList())
        val answers = List(2) { CompletableDeferred<NostrEvent?>() }
        var asked = 0
        coEvery { nostr.fetchNewestReplaceable(3, them, any(), any()) } coAnswers { answers[asked++].await() }

        val vm = FollowListViewModel(SavedStateHandle(mapOf("pubkey" to them)), nostr, feed, config)
        assertEquals(FollowingRead.LOADING, vm.followingRead.value)
        answers[0].complete(null)
        assertEquals(FollowingRead.NOT_FOUND, vm.followingRead.value)

        vm.retryFollowing()
        assertEquals(FollowingRead.LOADING, vm.followingRead.value)
        answers[1].complete(NostrEvent("e".repeat(64), them, 1L, 3, emptyList(), "", "s"))
        assertEquals(FollowingRead.READ, vm.followingRead.value)
        assertEquals("Not following anyone yet", followingEmptyLine(vm.followingRead.value))
    }
}
