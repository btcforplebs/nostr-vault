package com.nostrvault.ui.screens

import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.LongFormDraft
import com.nostrvault.data.model.PollDraft
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BroadcastTally
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.VaultPublishHandoff
import com.nostrvault.service.authorBlastrRelays
import com.nostrvault.service.authorWriteRelays
import com.nostrvault.service.broadcastConfirmed
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * An article, recipe or poll no relay took keeps its draft and its open form, says so, and can be tried again without
 * a second post. Through the app's own view model; only the relays and the signer are stand-ins.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ModeComposeUnsentDraftTest {
    @get:Rule val tmp = TemporaryFolder()

    private val me = PostingAccount.Lock("npub1me", "f".repeat(64))
    private val nostr = mockk<NostrService>(relaxed = true)
    private val notifications = mockk<com.nostrvault.ui.notification.NotificationManager>(relaxed = true)
    private lateinit var store: ComposerDraftStore

    /** What the relays answer: null when they never do until [answer] completes. */
    private var taken: suspend () -> Boolean = { true }
    private val asked = mutableListOf<NostrEvent>()
    private val postedOn = mutableListOf<NostrEvent>()
    private val signed = mutableListOf<NostrEvent>()
    private var onARelay = emptySet<String>()
    /** How many of the relays asked say they are done. */
    private var answering = Int.MAX_VALUE
    private var done = 0
    private var clock = System.currentTimeMillis() / 1000

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        store = ComposerDraftStore(File(tmp.root, "drafts"))
        mockkStatic("com.nostrvault.service.NostrServiceBroadcastKt")
        every { nostr.lockPostingAccount() } returns me
        coEvery { nostr.authorWriteRelays(any()) } returns listOf("wss://mine.example")
        every { nostr.authorBlastrRelays(any()) } returns listOf("wss://app.example")
        coEvery { nostr.broadcastConfirmed(any(), any()) } coAnswers {
            asked += arg<NostrEvent>(1)
            if (taken()) BroadcastTally.Outcome.ACCEPTED else BroadcastTally.Outcome.REFUSED
        }
        every { nostr.postEvent(any(), any()) } answers { postedOn += firstArg<NostrEvent>() }
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            NostrEvent("e${signed.size}".padEnd(64, '0'), me.hex, maxOf(clock, arg(7)), firstArg(), thirdArg(), secondArg(), "s")
                .also { signed += it }
        }
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } answers {
            repeat(minOf(answering, secondArg<List<String>>().size)) { arg<(() -> Unit)?>(3)?.invoke() }
            onARelay.filter { id -> firstArg<List<String>>().any { id in it } }.map { JsonObject(mapOf("id" to JsonPrimitive(it))) }
        }
    }

    @After fun tearDown() {
        Dispatchers.resetMain()
        unmockkAll()
    }

    /** The screen's saved state, as Android keeps it for a closed app. */
    private var saved = SavedStateHandle()

    /** Android closed the app after [from]'s last save and brings the screen back. */
    private fun restored(from: SavedStateHandle = saved): ModeComposeViewModel {
        val state = SavedStateHandle(from.keys().associateWith { from.get<Any>(it) })
        store = ComposerDraftStore(File(tmp.root, "drafts"))
        return composer(state.get<String>("kind")!!, state)
    }

    private fun composer(kind: String, state: SavedStateHandle = SavedStateHandle(mapOf("kind" to kind))): ModeComposeViewModel {
        saved = state
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me.hex)
        every { config.config } returns MutableStateFlow(HavenConfig())
        return ModeComposeViewModel(
            nostrService = nostr, blossomService = mockk(relaxed = true), reelsFeedService = mockk(relaxed = true),
            marketplaceFeedService = mockk(relaxed = true), notificationManager = notifications, configStore = config,
            draftStore = store, context = mockk(relaxed = true), savedStateHandle = state,
        )
    }

    /** Waits for the send, part of which runs on the IO threads. */
    private fun ModeComposeViewModel.settle() {
        val until = System.currentTimeMillis() + 5_000
        while (busy.value && System.currentTimeMillis() < until) Thread.sleep(5)
        assertFalse("still busy", busy.value)
    }

    private fun ModeComposeViewModel.article(title: String = "Bees", body: String = "They buzz.") {
        drafts!!.changed(ComposerDraft(ComposerDraft.Kind.ARTICLE, title = title, body = body), null)
        publishLongForm(LongFormDraft(title = title, summary = "", body = body)) { done++ }
        settle()
    }

    private fun ModeComposeViewModel.poll(question: String = "Honey?", endsIn: Long? = 86_400, at: Long = System.currentTimeMillis() / 1000) {
        drafts!!.changed(ComposerDraft(ComposerDraft.Kind.POLL, question = question, options = listOf("Yes", "No")), null)
        publishPoll(PollDraft(question, listOf("Yes", "No"), endsAt = endsIn?.let { at + it })) { done++ }
        settle()
    }

    private fun drafts(kind: ComposerDraft.Kind) = ComposerDraftStore(File(tmp.root, "drafts")).drafts(kind, me.hex)
    private fun d(e: NostrEvent) = e.tags.first { it[0] == "d" }[1]

    // ── Nothing took it ──

    @Test fun anArticleNoRelayTookKeepsItsDraftAndSaysSo() {
        taken = { false }
        val vm = composer("article")
        vm.article()
        assertEquals("the form stays open", 0, done)
        assertEquals(listOf("Bees"), drafts(ComposerDraft.Kind.ARTICLE).map { it.title })
        assertTrue(vm.error.value, vm.error.value!!.startsWith("Not sent"))
        assertTrue("this phone's relay would send it later on its own", postedOn.isEmpty())
    }

    @Test fun aPollNoRelayTookKeepsItsDraftAndSaysSo() {
        taken = { false }
        val vm = composer("poll")
        vm.poll()
        assertEquals(0, done)
        assertEquals(listOf("Honey?"), drafts(ComposerDraft.Kind.POLL).map { it.question })
        assertTrue(vm.error.value, vm.error.value!!.startsWith("Not sent"))
        assertTrue(postedOn.isEmpty())
    }

    @Test fun aRelayTookIt() {
        composer("article").article()
        composer("poll").poll()
        assertEquals(2, done)
        assertEquals(2, postedOn.size)
        assertTrue(drafts(ComposerDraft.Kind.ARTICLE).isEmpty() && drafts(ComposerDraft.Kind.POLL).isEmpty())
    }

    /** No outside relay set: this phone's own relay is the one that has to take it. */
    @Test fun withNoOutsideRelayThisPhonesRelayDecides() {
        coEvery { nostr.authorWriteRelays(any()) } returns null
        every { nostr.authorBlastrRelays(any()) } returns emptyList()
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig(ownerNpub = "npub1me"))
        every { nostr.configStore } returns config
        mockkObject(VaultPublishHandoff)
        for (stored in listOf(false, true)) {
            coEvery { VaultPublishHandoff.storeLocally(any(), any(), any(), any(), any()) } returns stored
            composer("article").article()
            assertEquals(if (stored) 1 else 0, done)
        }
        assertTrue("no outside relay asked", asked.isEmpty())
    }

    @Test fun theDraftIsThereUntilTheAnswer() {
        val answer = CompletableDeferred<Boolean>()
        taken = { answer.await() }
        val vm = composer("article")
        vm.drafts!!.changed(ComposerDraft(ComposerDraft.Kind.ARTICLE, title = "Bees", body = "b"), null)
        vm.publishLongForm(LongFormDraft("Bees", "", "b")) { done++ }
        val until = System.currentTimeMillis() + 5_000
        while (asked.isEmpty() && System.currentTimeMillis() < until) Thread.sleep(5)
        assertEquals(0, done)
        assertNotNull("killed now, the draft and its try are on disk", drafts(ComposerDraft.Kind.ARTICLE).single().attempt)
        answer.complete(true)
        vm.settle()
        assertEquals(1, done)
        assertTrue(drafts(ComposerDraft.Kind.ARTICLE).isEmpty())
    }

    // ── Trying again ──

    @Test fun tryingAgainSendsTheSameArticle() {
        taken = { false }
        val vm = composer("article")
        vm.article()
        taken = { true }
        vm.article()
        assertEquals("signed once", 1, signed.size)
        assertEquals(1, asked.map { it.id }.distinct().size)
        assertEquals(1, done)
        assertTrue(drafts(ComposerDraft.Kind.ARTICLE).isEmpty())
    }

    @Test fun aChangedArticleReplacesTheFirstTry() {
        taken = { false }
        val vm = composer("article")
        vm.article()
        taken = { true }
        vm.article(title = "Bees and honey", body = "New text")
        val (first, second) = signed
        assertEquals("the same address, so it replaces it", d(first), d(second))
        assertTrue(second.createdAt > first.createdAt)
        assertEquals("New text", second.content)
    }

    @Test fun anArticleTriedAgainFromItsSavedDraftIsNotASecondOne() {
        taken = { false }
        composer("article").article()
        taken = { true }
        // The app was restarted; the draft is opened from the list days later.
        val vm = composer("article")
        val saved = drafts(ComposerDraft.Kind.ARTICLE).single()
        store = ComposerDraftStore(File(tmp.root, "drafts"))
        vm.drafts!!.open(saved)
        vm.article()
        assertEquals(1, asked.map(::d).distinct().size)
        assertTrue(drafts(ComposerDraft.Kind.ARTICLE).isEmpty())
    }

    @Test fun anOldTryIsSignedAnewAtTheSameAddress() {
        taken = { false }
        clock -= 3 * 86_400
        val vm = composer("article")
        vm.article()
        clock += 3 * 86_400
        taken = { true }
        vm.article()
        assertEquals(2, signed.size)
        assertEquals(d(signed[0]), d(signed[1]))
        assertTrue("not dated three days ago", signed[1].createdAt >= clock)
    }

    @Test fun twoArticlesWithOneTitleStayTwo() {
        composer("article").article()
        composer("article").article()
        assertNotEquals(d(signed[0]), d(signed[1]))
    }

    @Test fun tryingAgainSendsTheSamePoll() {
        taken = { false }
        val vm = composer("poll")
        vm.poll()
        taken = { true }
        vm.poll()
        assertEquals(1, signed.size)
        assertEquals(1, asked.map { it.id }.distinct().size)
        assertEquals(1, done)
    }

    @Test fun aChangedPollGoesOutWhenNoRelayHoldsTheFirst() {
        taken = { false }
        val vm = composer("poll")
        vm.poll()
        taken = { true }
        vm.poll(question = "Honey or jam?")
        assertEquals(listOf("Honey?", "Honey or jam?"), signed.map { it.content })
        assertEquals(1, done)
    }

    @Test fun aChangedPollIsNotASecondOneWhenTheFirstDidArrive() {
        taken = { false }
        val vm = composer("poll")
        vm.poll()
        onARelay = setOf(signed.single().id)
        taken = { true }
        vm.poll(question = "Honey or jam?")
        assertEquals("nothing new signed", 1, signed.size)
        assertEquals(0, done)
        assertTrue(vm.error.value!!.contains("already posted"))
        assertEquals("the changes are kept", "Honey or jam?", drafts(ComposerDraft.Kind.POLL).single().question)
    }

    @Test fun aChangedPollWaitsWhenNobodyCanSay() {
        taken = { false }
        val vm = composer("poll")
        vm.poll()
        answering = 0
        vm.poll(question = "Honey or jam?")
        assertEquals(1, signed.size)
        assertEquals(ModeComposeViewModel.MAYBE_OUT, vm.error.value)
    }

    @Test fun oneSilentRelayMayHoldTheFirstPoll() {
        taken = { false }
        val vm = composer("poll")
        vm.poll()
        answering = 1
        taken = { true }
        vm.poll(question = "Honey or jam?")
        assertEquals("nothing new signed", 1, signed.size)
        assertEquals(ModeComposeViewModel.MAYBE_OUT, vm.error.value)
        vm.poll()
        assertEquals("put back as it was, the same poll goes out", 1, asked.map { it.id }.distinct().size)
        assertEquals(1, done)
    }

    // ── Android closed the app ──

    @Test fun aRestoredArticleKeepsItsAddressAndDraft() {
        taken = { false }
        composer("article").article()
        taken = { true }
        val vm = restored()
        vm.article(body = "Changed after")
        assertEquals("one address", 1, asked.map(::d).distinct().size)
        assertTrue(drafts(ComposerDraft.Kind.ARTICLE).isEmpty())
    }

    @Test fun aRestoredPollIsTheSamePoll() {
        taken = { false }
        composer("poll").poll()
        taken = { true }
        restored().poll()
        assertEquals("one poll", 1, asked.map { it.id }.distinct().size)
        assertTrue(drafts(ComposerDraft.Kind.POLL).isEmpty())
    }

    @Test fun closedWhileSendingAndPostedMeanwhileIsNotPostedAgain() {
        val answer = CompletableDeferred<Boolean>()
        for (kind in listOf("article", "poll")) {
            taken = { answer.await() }
            asked.clear(); signed.clear()
            val vm = composer(kind)
            fun form() = if (kind == "poll") ComposerDraft(ComposerDraft.Kind.POLL, question = "Q", options = listOf("a", "b"))
                else ComposerDraft(ComposerDraft.Kind.ARTICLE, title = "Bees", body = "b")
            fun ModeComposeViewModel.send() {
                drafts!!.changed(form(), null)
                if (kind == "poll") publishPoll(PollDraft("Q", listOf("a", "b"))) {} else publishLongForm(LongFormDraft("Bees", "", "b")) {}
            }
            vm.send()
            // Android keeps the screen's state now; the relay answers later, then the app is closed.
            val then = SavedStateHandle(saved.keys().associateWith { saved.get<Any>(it) })
            answer.complete(true)
            vm.settle()
            val again = restored(then)
            assertEquals(ModeComposeViewModel.ALREADY_POSTED, again.error.value)
            again.send(); again.settle()
            assertEquals("signed once", 1, signed.size)
            // Closed again before the screen was left, as often as Android likes.
            repeat(2) {
                val later = restored()
                assertEquals(ModeComposeViewModel.ALREADY_POSTED, later.error.value)
                later.send(); later.settle()
            }
            assertEquals("still once", 1, signed.size)
            again.drafts!!.saveNow(form(), null)
            assertTrue("no draft of what is out", drafts(again.drafts!!.kind).isEmpty())
            again.drafts!!.saveNow(form().copy(title = "Other", question = "Other"), null)
            assertEquals("new words are kept", 1, drafts(again.drafts!!.kind).size)
        }
    }

    @Test fun aRestoredComposerDiscardsAsBefore() {
        val vm = composer("article")
        vm.drafts!!.saveNow(ComposerDraft(ComposerDraft.Kind.ARTICLE, title = "New"), null)
        val again = restored()
        assertFalse(again.drafts!!.editsSavedDraft)
        again.drafts!!.discard()
        assertTrue(drafts(ComposerDraft.Kind.ARTICLE).isEmpty())

        composer("article").drafts!!.saveNow(ComposerDraft(ComposerDraft.Kind.ARTICLE, title = "Old"), null)
        composer("article").drafts!!.open(drafts(ComposerDraft.Kind.ARTICLE).single())
        val picked = restored()
        assertTrue(picked.drafts!!.editsSavedDraft)
        picked.drafts!!.discard()
        assertEquals(1, drafts(ComposerDraft.Kind.ARTICLE).size)
    }

    // ── Typed while it was sending ──

    @Test fun whatIsTypedWhileAnArticleSendsIsKeptAndUpdatesIt() {
        val answer = CompletableDeferred<Boolean>()
        taken = { answer.await() }
        val vm = composer("article")
        fun form(body: String) = ComposerDraft(ComposerDraft.Kind.ARTICLE, title = "Bees", body = body)
        vm.drafts!!.changed(form("b"), null)
        vm.publishLongForm(LongFormDraft("Bees", "", "b")) { done++ }
        vm.drafts!!.changed(form("b and more"), null)
        answer.complete(true)
        vm.settle()
        assertEquals("the form stays open", 0, done)
        assertEquals(ModeComposeViewModel.CHANGED_SINCE, vm.error.value)
        assertEquals("b and more", drafts(ComposerDraft.Kind.ARTICLE).single().body)
        vm.article(body = "b and more")
        assertEquals("the same article, updated", d(signed[0]), d(signed[1]))
        assertTrue(signed[1].createdAt > signed[0].createdAt)
        assertEquals(1, done)
        assertTrue(drafts(ComposerDraft.Kind.ARTICLE).isEmpty())
    }

    @Test fun anotherDraftCannotBeOpenedWhileOneIsSending() {
        composer("article").drafts!!.saveNow(ComposerDraft(ComposerDraft.Kind.ARTICLE, title = "Other"), null)
        val answer = CompletableDeferred<Boolean>()
        taken = { answer.await() }
        val vm = composer("article")
        assertEquals(1, vm.drafts!!.others.value.size)
        vm.drafts!!.changed(ComposerDraft(ComposerDraft.Kind.ARTICLE, title = "Bees", body = "b"), null)
        vm.publishLongForm(LongFormDraft("Bees", "", "b")) { done++ }
        assertTrue(vm.drafts!!.others.value.isEmpty())
        answer.complete(false)
        vm.settle()
        assertEquals("back once it's over", listOf("Other"), vm.drafts!!.others.value.map { it.title })
    }

    @Test fun aSignerThatRefusesKeepsTheDraft() {
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } returns null
        val vm = composer("article")
        vm.article()
        assertEquals(1, drafts(ComposerDraft.Kind.ARTICLE).size)
        assertNull(drafts(ComposerDraft.Kind.ARTICLE).single().attempt)
        assertEquals(0, done)
    }

    @Test fun theSameTryIsKnownByWhatItSays() {
        val now = 1_000_000L
        fun poll(ends: Long?, q: String = "Q") = PollDraft(q, listOf("a", "b"), endsAt = ends)
        fun attempt(p: PollDraft) = SendAttempt(SendAttempt.of(p), now, NostrEvent("1", me.hex, now, 1068, p.tags(emptyList()), p.question, "s"))
        val day = attempt(poll(now + 86_400))
        assertTrue("still one day from the tap", day.repeatsPoll(poll(now + 60 + 86_400), now + 60))
        assertFalse("another closing time", day.repeatsPoll(poll(now + 60 + 3_600), now + 60))
        assertFalse("over by now", day.repeatsPoll(poll(now + 2 * 86_400), now + 86_400))
        assertFalse(day.repeatsPoll(poll(now + 86_400, "Other"), now))
        assertTrue("a picked time", day.repeatsPoll(poll(now + 86_400), now + 500))
        assertTrue(attempt(poll(null)).repeatsPoll(poll(null), now + 9_999_999))
        assertFalse(attempt(poll(null)).repeatsPoll(poll(now + 86_400), now))
    }
}
