package com.nostrvault.ui.screens

import android.content.Context
import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.Draft
import com.nostrvault.data.model.DraftEvents
import com.nostrvault.data.model.PickedOnlyMark
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BroadcastTally
import com.nostrvault.service.DraftService
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.PendingPostManager
import com.nostrvault.service.RelayAnswer
import com.nostrvault.service.isReadOnlyAccount
import com.nostrvault.service.publishOnlyTo
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkStatic
import io.mockk.verify
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * A draft an iPhone or Mac saved for chosen relays, opened and posted here
 * through the real composer: it goes to those relays and nowhere else.
 * Uses only what the app had before it knew the tag, so it also runs, and
 * fails, on that code.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ComposeChosenRelaysTest {
    private val tag = "nv-only-relays"
    private val a = "wss://one.example"
    private val b = "wss://two.example"
    private val me = PostingAccount.Lock("npub1me", "f".repeat(64))

    private val nostr = mockk<NostrService>(relaxed = true)
    private val pending = mockk<PendingPostManager>(relaxed = true)
    private val saved = MutableStateFlow<List<Draft>>(emptyList())
    private val drafts = mockk<DraftService>(relaxed = true)
    private val signedTags = mutableListOf<List<List<String>>>()
    private val sentOnlyTo = mutableListOf<List<String>>()
    private val sentTags = mutableListOf<List<List<String>>>()
    private var goOut: (() -> Unit)? = null

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkStatic("com.nostrvault.service.NostrServiceSigningKt", "com.nostrvault.service.NostrServiceStrictPublishKt")
        every { nostr.profiles } returns MutableStateFlow(emptyMap())
        every { nostr.serverLists } returns MutableStateFlow(emptyMap())
        every { nostr.outboxRelays } returns MutableStateFlow(emptyMap())
        every { nostr.lockPostingAccount() } returns me
        every { nostr.isReadOnlyAccount() } returns false
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            signedTags += thirdArg<List<List<String>>>()
            NostrEvent("e".repeat(64), me.hex, 1_793_000_000, firstArg<Int>(), thirdArg(), secondArg(), "s")
        }
        coEvery { nostr.publishOnlyTo(any(), any(), any()) } answers {
            val relays = thirdArg<List<String>>()
            sentOnlyTo += relays
            sentTags += secondArg<NostrEvent>().tags
            relays.map { RelayAnswer(it, true, "") }
        }
        every { pending.isSending(any()) } returns false
        every { pending.launchSend(any(), any()) } answers {
            runBlocking { secondArg<suspend CoroutineScope.() -> Unit>()() }
            mockk<Job>(relaxed = true)
        }
        every { pending.startPost(any(), any(), any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            val event = firstArg<NostrEvent>()
            val publish = arg<(NostrEvent, (BroadcastTally.Outcome?) -> Unit) -> Unit>(9)
            goOut = { publish(event) {} }
        }
        every { drafts.drafts } returns saved
        every { drafts.findDraft(any()) } answers { saved.value.firstOrNull { it.id == firstArg<String>() } }
        every { drafts.saveDraft(any(), any()) } answers { firstArg() }
    }

    @After fun tearDown() {
        Dispatchers.resetMain()
        unmockkStatic("com.nostrvault.service.NostrServiceSigningKt", "com.nostrvault.service.NostrServiceStrictPublishKt")
    }

    /** A draft as the relay hands it back, opened. */
    private fun fetched(vararg extra: List<String>, at: Long = 1_793_000_000): Draft =
        DraftEvents.fromEvent("gm chosen few", me.hex, listOf(listOf("d", "d1"), listOf("k", "1")) + extra, at)!!

    private fun composer(vararg state: Pair<String, String>): ComposeNoteViewModel {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig())
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me.hex)
        return ComposeNoteViewModel(
            nostrService = nostr, feedService = mockk(relaxed = true), pendingPostManager = pending, draftService = drafts,
            blossomService = mockk(relaxed = true), configStore = config, mediaPostQueue = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true), blossomPickerMedia = mockk(relaxed = true),
            emojiPalette = mockk<com.nostrvault.data.local.EmojiPaletteStore>(relaxed = true).also {
                every { it.state } returns MutableStateFlow(com.nostrvault.data.local.EmojiPalette.State())
            },
            emojiList = mockk<com.nostrvault.service.EmojiListRepository>(relaxed = true).also {
                every { it.library } returns MutableStateFlow(com.nostrvault.service.EmojiListRepository.Library())
            },
            context = mockk<Context>(relaxed = true), savedStateHandle = SavedStateHandle(mapOf(*state)),
        )
    }

    private fun open(draft: Draft, vararg state: Pair<String, String>): ComposeNoteViewModel {
        saved.value = listOf(draft)
        return composer("draftId" to draft.id, *state)
    }

    private fun postsEverywhere(times: Int) = verify(exactly = times) { nostr.postEvent(any(), any()) }

    // Rule 1

    @Test fun aDraftForChosenRelaysIsPostedOnlyToThem() {
        open(fetched(listOf(tag, a, b))).publish { }
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(a, b)), sentOnlyTo)
    }

    @Test fun savingItAgainKeepsTheTag() {
        val again = open(fetched(listOf(tag, a, b))).draftOf("gm, edited")
        assertTrue(listOf(tag, a, b) in DraftEvents.tagsToSave(again))
    }

    /** The same on a reply, whose tags are kept as they came. */
    @Test fun aReplyDraftKeepsTheTagToo() {
        val reply = fetched(listOf(tag, a), listOf("e", "1".repeat(64), "", "reply"), listOf("p", "2".repeat(64)))
        assertEquals(1, DraftEvents.tagsToSave(reply).count { it == listOf(tag, a) })
    }

    /** iOS may write the address with a trailing slash. */
    @Test fun aTrailingSlashStillReachesTheRelay() {
        open(fetched(listOf(tag, "$a/"))).publish { }
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(a)), sentOnlyTo)
    }

    // Rule 2

    @Test fun aTagWithNoRelaysIsNotPostedAndSaysWhy() {
        val vm = open(fetched(listOf(tag)))
        vm.publish { }
        goOut?.invoke()
        postsEverywhere(0)
        assertNull("nothing is even queued", goOut)
        assertTrue(signedTags.isEmpty())
        assertNotNull(vm.error.value)
        assertTrue(vm.error.value!!, vm.error.value!!.contains("none are saved with it"))
        assertTrue(listOf(tag) in DraftEvents.tagsToSave(vm.draftOf("gm")))
    }

    /** A Mac can pick a mesh relay; this phone can't reach it, so nothing goes anywhere. */
    @Test fun relaysThisPhoneCannotReachAreNotReplacedByOthers() {
        val vm = open(fetched(listOf(tag, "ws://npub1x.fips:3355")))
        vm.publish { }
        goOut?.invoke()
        postsEverywhere(0)
        assertTrue(vm.error.value.orEmpty(), vm.error.value.orEmpty().contains("npub1x.fips"))
    }

    // Rule 3

    @Test fun aNewerCopyWithoutTheTagKeepsTheChosenRelays() {
        val older = fetched(listOf(tag, a), at = 1_793_000_000)
        val newer = fetched(at = 1_793_000_100)
        for ((local, relay) in listOf(older to newer, newer to older)) {
            val merged = DraftEvents.merge(listOf(local), listOf(relay)).single()
            assertEquals(newer.updatedAt, merged.updatedAt)
            assertTrue(listOf(tag, a) in DraftEvents.tagsToSave(merged))
            goOut = null
            sentOnlyTo.clear()
            open(merged).publish { }
            goOut!!()
            assertEquals(listOf(listOf(a)), sentOnlyTo)
        }
        postsEverywhere(0)
    }

    // Rule 4

    @Test fun theTagIsNeverOnThePublishedPost() {
        open(fetched(listOf(tag, a, b))).publish { }
        assertEquals(1, signedTags.size)
        assertFalse(signedTags.toString(), signedTags.toString().contains(tag))
        assertFalse(signedTags.toString(), signedTags.toString().contains("one.example"))
    }

    /** The Vault's mark is on every post for chosen relays, once, and on no other. */
    @Test fun aPostForChosenRelaysIsMarkedForTheVault() {
        val mark = listOf("nostr-vault", "picked-relays-only")
        open(fetched(listOf(tag, a))).publish { }
        goOut!!()
        composer("relays" to b, "text" to "Live now: Ann").publish { }
        goOut!!()
        assertEquals(listOf(1, 1), sentTags.map { tags -> tags.count { it == mark } })
        assertEquals("signed with it, not signed again", 2, signedTags.size)
        signedTags.clear()
        open(fetched()).publish { }
        goOut!!()
        assertFalse(PickedOnlyMark.isOn(signedTags.single()))
        postsEverywhere(1)
    }

    /** Relays known only after signing: signed again with the mark, never out without it. */
    @Test fun relaysThatArriveDuringTheCountdownAreMarkedToo() {
        val plain = fetched()
        open(plain).publish { }
        saved.value = DraftEvents.merge(listOf(plain), listOf(fetched(listOf(tag, a), at = 1_792_000_000)))
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } returns null
        goOut!!()
        assertTrue("not signed, not sent", sentTags.isEmpty())
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            NostrEvent("d".repeat(64), me.hex, 1_793_000_001, firstArg<Int>(), thirdArg(), secondArg(), "s")
        }
        goOut!!()
        assertTrue(PickedOnlyMark.isOn(sentTags.single()))
        assertEquals(listOf(listOf(a)), sentOnlyTo)
        postsEverywhere(0)
    }

    // Rule 5

    /** The copy that names the relays arrives while the countdown runs. */
    @Test fun relaysThatArriveDuringTheCountdownStillCount() {
        val plain = fetched()
        open(plain).publish { }
        saved.value = DraftEvents.merge(listOf(plain), listOf(fetched(listOf(tag, a), at = 1_792_000_000)))
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(a)), sentOnlyTo)
    }

    /** The composer showed one relay at the tap; a newer copy naming more must not widen the send. */
    @Test fun aNewerListDuringTheCountdownDoesNotChangeTheSend() {
        open(fetched(listOf(tag, a))).publish { }
        saved.value = listOf(fetched(listOf(tag, a, b), at = 1_793_000_100))
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(a)), sentOnlyTo)
    }

    /** The same when the relays came from the Relays feed, not the draft. */
    @Test fun aLateDraftListDoesNotReplaceTheComposersRelays() {
        open(fetched(), "relays" to b).publish { }
        saved.value = listOf(fetched(listOf(tag, a), at = 1_793_000_100))
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(b)), sentOnlyTo)
    }

    /** A switch of account hides the draft from the list; the post must not widen for it. */
    @Test fun aDraftThatLeavesTheListKeepsItsRelays() {
        val vm = open(fetched(listOf(tag, a)))
        vm.publish { }
        saved.value = emptyList()
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(a)), sentOnlyTo)
    }

    /** No relay took it: the draft stays, to try again on the same relays. */
    @Test fun aRefusedPostKeepsItsDraftAndARetryGoesToTheSameRelays() {
        coEvery { nostr.publishOnlyTo(any(), any(), any()) } answers {
            sentOnlyTo += thirdArg<List<String>>()
            thirdArg<List<String>>().map { RelayAnswer(it, false, "blocked") }
        }
        open(fetched(listOf(tag, a))).publish { }
        goOut!!()
        verify(exactly = 0) { drafts.deleteSentDraft(any(), any()) }
        composer("draftId" to "d1").publish { }
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(a), listOf(a)), sentOnlyTo)
    }

    // Rule 6

    @Test fun aPostStartedHereForChosenRelaysWritesTheTag() {
        val draft = composer("relays" to "$a,$b").draftOf("gm")
        assertTrue(listOf(tag, a, b) in DraftEvents.tagsToSave(draft))
    }

    /** An ordinary draft picked in a Relays-feed composer stays on its relays; a draft's own relays win. */
    @Test fun theComposersRelaysAreUsedOnlyWhenTheDraftHasNone() {
        open(fetched(), "relays" to b).publish { }
        goOut!!()
        open(fetched(listOf(tag, a)), "relays" to b).publish { }
        goOut!!()
        postsEverywhere(0)
        assertEquals(listOf(listOf(b), listOf(a)), sentOnlyTo)
    }

    // Rule 7

    @Test fun anOrdinaryDraftPostsAsBefore() {
        val vm = open(fetched())
        assertEquals(listOf(listOf("d", "d1"), listOf("k", "1")), DraftEvents.tagsToSave(vm.draftOf("gm")))
        vm.publish { }
        goOut!!()
        postsEverywhere(1)
        coVerify(exactly = 0) { nostr.publishOnlyTo(any(), any(), any()) }
        assertNull(vm.error.value)
    }
}
