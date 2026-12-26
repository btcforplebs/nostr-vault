package com.nostrvault.ui.screens.profile

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.service.BroadcastTally
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/**
 * Edit Profile twice in a row: the second save was built on the relays' copy from before the first, so a name just
 * saved went back to the old one (Android hunt 2026-12-22, bug 13).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ProfileSaveKeepsLastSaveTest {
    private val dispatcher = StandardTestDispatcher()
    private val scope = TestScope(dispatcher)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val notifications = mockk<NotificationManager>(relaxed = true)
    private val shown = MutableStateFlow(mapOf("hex-a" to FeedProfile(pubkey = "hex-a", name = "old", about = "bio", createdAt = 100)))
    /** The relays' copy, which lags behind. */
    private val onRelays = NostrEvent("id0", "hex-a", 100, 0, emptyList(), """{"name":"old","about":"bio","bot":"kept"}""", "sig")
    /** Each lookup's answer, in order; the relays' copy after that. */
    private val lookups = ArrayDeque<CompletableDeferred<NostrService.ReplaceableLookup>>()
    private val sent = mutableListOf<NostrEvent>()
    private val outcomes = mutableListOf<(BroadcastTally.Outcome) -> Unit>()
    private val active = MutableStateFlow("hex-a")
    private lateinit var vm: ProfileEditViewModel

    private fun found() = NostrService.ReplaceableLookup(event = onRelays, asked = 1, answered = 1)

    @Before fun setUp() {
        Dispatchers.setMain(dispatcher)
        every { nostr.profiles } returns shown
        every { nostr.showLocalProfile(any(), any()) } answers {
            val p = secondArg<FeedProfile?>()
            shown.value = if (p == null) shown.value - firstArg<String>() else shown.value + (firstArg<String>() to p)
        }
        every { nostr.outboxRelays } returns MutableStateFlow(emptyMap())
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.lockPostingAccount() } returns PostingAccount.Lock(npub = "npub-a", hex = "hex-a")
        coEvery { nostr.lookupNewestReplaceable(0, "hex-b", any(), any(), any()) } answers {
            NostrService.ReplaceableLookup(onRelays.copy(id = "id-b", pubkey = "hex-b", content = """{"name":"bob"}"""), asked = 1, answered = 1)
        }
        coEvery { nostr.lookupNewestReplaceable(0, "hex-a", any(), any(), any()) } coAnswers {
            lookups.removeFirstOrNull()?.await() ?: found()
        }
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            // As the signer: now, or notBefore when that is later.
            NostrEvent("id${sent.size + 1}", active.value, maxOf(200L, arg<Long>(7)), 0, arg(2), arg(1), "sig")
        }
        every { nostr.postProfile(any(), any(), any()) } answers { sent += firstArg<NostrEvent>(); outcomes += secondArg<(BroadcastTally.Outcome) -> Unit>() }
        val config = mockk<ConfigStore> { every { activeAccountHexPubkey } returns active }
        vm = ProfileEditViewModel(nostr, config, notifications, scope, mockk(relaxed = true), ProfileMetadataPublisher(nostr, notifications))
    }

    @After fun tearDown() = Dispatchers.resetMain()

    /** Opens, edits and saves; [answer] is what this save's lookup gets (the form's own refresh runs before it). */
    private fun save(answer: CompletableDeferred<NostrService.ReplaceableLookup>? = null, edit: ProfileEditViewModel.() -> Unit) {
        vm.open()
        scope.testScheduler.runCurrent()
        answer?.let { lookups += it }
        vm.edit()
        vm.save()
        scope.testScheduler.runCurrent()
    }

    private fun last(key: String) = Json.parseToJsonElement(sent.last().content).jsonObject[key]?.jsonPrimitive?.content

    @Test fun `the second save keeps the first save's name while the relays lag`() {
        save { setName("new") }
        scope.advanceUntilIdle()
        outcomes.last()(BroadcastTally.Outcome.ACCEPTED)
        scope.advanceUntilIdle()
        save { setAbout("new bio") }
        scope.advanceUntilIdle()

        assertEquals("new", last("name"))
        assertEquals("new bio", last("about"))
        assertEquals("kept", last("bot"))
        assertEquals("later than the first, or relays may keep that one", true, sent[1].createdAt > sent[0].createdAt)
    }

    @Test fun `a save made while the first is still looking up keeps its name`() {
        val slow = CompletableDeferred<NostrService.ReplaceableLookup>()
        save(slow) { setName("new") }
        save { setAbout("new bio") }
        slow.complete(found())
        scope.advanceUntilIdle()

        assertEquals("new", last("name"))
        assertEquals("new bio", last("about"))
        assertEquals("new", shown.value["hex-a"]?.name)
    }

    @Test fun `a first save that fails goes out with the second`() {
        val slow = CompletableDeferred<NostrService.ReplaceableLookup>()
        save(slow) { setName("new"); setAbout("") }
        save { setWebsite("https://new.example") }
        slow.complete(NostrService.ReplaceableLookup(event = null, asked = 1, answered = 0))
        scope.advanceUntilIdle()

        assertEquals(1, sent.size)
        assertEquals("new", last("name"))
        assertNull("a cleared field stays cleared", last("about"))
        assertEquals("https://new.example", last("website"))
    }

    @Test fun `when both fail the page goes back and the form keeps everything typed`() {
        val silent = NostrService.ReplaceableLookup(event = null, asked = 1, answered = 0)
        val slow = CompletableDeferred<NostrService.ReplaceableLookup>()
        save(slow) { setName("new") }
        save(CompletableDeferred(silent)) { setAbout("new bio") }
        slow.complete(silent)
        scope.advanceUntilIdle()

        verify(exactly = 1) { notifications.showError(ProfileEditViewModel.SAVE_FAILED) }
        assertEquals("old", shown.value["hex-a"]?.name)
        assertEquals("bio", shown.value["hex-a"]?.about)
        vm.open()
        assertEquals("new", vm.name.value)
        assertEquals("new bio", vm.about.value)
    }

    @Test fun `a second save that fails goes back to the first once a relay has it`() {
        save { setName("new") }
        scope.advanceUntilIdle()
        outcomes.last()(BroadcastTally.Outcome.ACCEPTED)
        scope.advanceUntilIdle()
        save { setAbout("new bio") }
        scope.advanceUntilIdle()
        outcomes.last()(BroadcastTally.Outcome.REFUSED)
        scope.advanceUntilIdle()

        assertEquals("new", shown.value["hex-a"]?.name)
        assertEquals("bio", shown.value["hex-a"]?.about)
    }

    @Test fun `a refused name you then discard is not published by a later save`() {
        save { setName("new") }
        scope.advanceUntilIdle()
        outcomes.last()(BroadcastTally.Outcome.REFUSED)
        scope.advanceUntilIdle()
        vm.open()
        vm.close()
        save { setAbout("new bio") }
        scope.advanceUntilIdle()

        assertEquals("old", last("name"))
        assertEquals("new bio", last("about"))
    }

    @Test fun `a name refused while the form is open again goes out with the next save`() {
        save { setName("new") }
        scope.advanceUntilIdle()
        vm.open()
        scope.testScheduler.runCurrent()
        assertEquals(false, vm.hasChanges())
        outcomes.last()(BroadcastTally.Outcome.REFUSED)
        scope.advanceUntilIdle()
        assertEquals("new", vm.name.value)
        assertEquals("Save is offered again", true, vm.hasChanges())
        vm.setAbout("new bio")
        vm.save()
        scope.advanceUntilIdle()

        assertEquals("new", last("name"))
        assertEquals("new bio", last("about"))
    }

    @Test fun `a refused name discarded in the open form is dropped`() {
        save { setName("new") }
        scope.advanceUntilIdle()
        vm.open()
        scope.testScheduler.runCurrent()
        outcomes.last()(BroadcastTally.Outcome.REFUSED)
        scope.advanceUntilIdle()
        vm.close()
        save { setAbout("new bio") }
        scope.advanceUntilIdle()

        assertEquals("old", last("name"))
    }

    /** Another device's profile lands while the name is on its way: the name typed here is kept, the rest is theirs. */
    @Test fun `a newer profile from another device doesn't replace a waiting name`() {
        val other = found().copy(event = NostrEvent("id9", "hex-a", 150, 0, emptyList(), """{"name":"other","about":"bio","bot":"kept"}""", "sig"))
        every { nostr.profileRepository } returns mockk {
            every { parseMetadataContent(any(), any(), any()) } returns (FeedProfile(pubkey = "hex-a", name = "other", about = "bio") to true)
        }
        val slowOpen = CompletableDeferred<NostrService.ReplaceableLookup>()
        val slowSave = CompletableDeferred<NostrService.ReplaceableLookup>()
        lookups += slowOpen
        vm.open()
        scope.testScheduler.runCurrent()
        lookups += slowSave
        vm.setName("new")
        vm.save()
        scope.testScheduler.runCurrent()
        slowOpen.complete(other)
        scope.testScheduler.runCurrent()
        lookups += CompletableDeferred(other)
        vm.open()
        scope.testScheduler.runCurrent()
        assertEquals("new", vm.name.value)
        vm.setAbout("new bio")
        vm.save()
        slowSave.complete(other)
        lookups += CompletableDeferred(other)
        scope.advanceUntilIdle()

        assertEquals(listOf("new", "new"), sent.map { Json.parseToJsonElement(it.content).jsonObject["name"]?.jsonPrimitive?.content })
        assertEquals("new bio", last("about"))
    }

    private fun switchTo(account: String) {
        active.value = account
        every { nostr.lockPostingAccount() } returns PostingAccount.Lock(npub = "npub-$account", hex = account)
    }

    /** Saves a name on A and one on B; A's answer comes last. */
    private fun saveOnBoth(answerForA: BroadcastTally.Outcome) {
        shown.value += "hex-b" to FeedProfile(pubkey = "hex-b", name = "bob", createdAt = 100)
        save { setName("new") }
        scope.advanceUntilIdle()
        switchTo("hex-b")
        save { setName("bobby") }
        scope.advanceUntilIdle()
        outcomes.first()(answerForA)
        scope.advanceUntilIdle()
    }

    @Test fun `a save refused after one on another account is said and its page goes back`() {
        saveOnBoth(BroadcastTally.Outcome.REFUSED)
        verify(exactly = 1) { notifications.showError(ProfileEditViewModel.SAVE_REFUSED) }
        assertEquals("old", shown.value["hex-a"]?.name)
        assertEquals("the other account's save stands", "bobby", shown.value["hex-b"]?.name)
        vm.open()
        assertEquals("nothing of A in B's form", "bobby", vm.name.value)
        vm.close()
        switchTo("hex-a")
        vm.open()
        assertEquals("the form still has it, as the message says", "new", vm.name.value)
        assertEquals(true, vm.hasChanges())
    }

    @Test fun `both accounts' saves can be refused, each on its own`() {
        saveOnBoth(BroadcastTally.Outcome.REFUSED)
        outcomes.last()(BroadcastTally.Outcome.REFUSED)
        scope.advanceUntilIdle()
        verify(exactly = 2) { notifications.showError(ProfileEditViewModel.SAVE_REFUSED) }
        assertEquals(listOf("old", "bob"), listOf("hex-a", "hex-b").map { shown.value[it]?.name })
    }

    @Test fun `a save accepted after one on another account leaves both names`() {
        saveOnBoth(BroadcastTally.Outcome.ACCEPTED)
        assertEquals(listOf("new", "bobby"), listOf("hex-a", "hex-b").map { shown.value[it]?.name })
        verify(exactly = 0) { notifications.showError(any(), any(), any()) }
    }
}
