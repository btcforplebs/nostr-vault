package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.DeletedNotesStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.slot
import io.mockk.unmockkObject
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.security.SecureRandom
import java.util.Collections

/**
 * Following Backup > Restore: a list that wasn't published used to stay on screen as if it had been, with no message,
 * until the relays' old copy replaced it (Android hunt 2026-12-22, bug 10).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class RestoreFollowListFailTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun throwaway(): String {
        val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
        return bytes.joinToString("") { "%02x".format(it) }
    }

    private val accountA = throwaway()
    private val importedB = throwaway()
    private val x = throwaway()
    private val y = throwaway()
    private val lockA = PostingAccount.Lock(npub = HavenBridge.encodeNpub(accountA)!!, hex = accountA)
    private lateinit var feed: FeedService
    private lateinit var nostr: NostrService
    private val notifications = mockk<NotificationManager>(relaxed = true)
    private val signed = Collections.synchronizedList(mutableListOf<NostrEvent>())

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        val deleted = DeletedNotesStore(tmp.root)
        mockkObject(DeletedNotesStore.Companion)
        every { DeletedNotesStore.shared } returns deleted
        nostr = mockk(relaxed = true)
        every { nostr.activeHexPubkey } returns accountA
        every { nostr.lockPostingAccount() } returns lockA
        every { nostr.profiles } returns MutableStateFlow(emptyMap())
        // Account A has a relay list of its own and both its relays answered: the list is known to be empty.
        coEvery { nostr.ownListRelays(accountA) } returns listOf("wss://own.example", "wss://own2.example")
        coEvery { nostr.lookupNewestReplaceable(3, accountA, any(), any(), any()) } returns
            NostrService.ReplaceableLookup(null, asked = 3, answered = 3, answeredBy = setOf("wss://own.example", "wss://own2.example", "wss://purplepag.es"))
        val tags = slot<List<List<String>>>()
        coEvery { nostr.signEventAsync(3, any(), capture(tags), any(), any(), any(), any(), any()) } answers {
            NostrEvent(
                id = signed.size.toString().padStart(64, '0'), pubkey = accountA,
                createdAt = System.currentTimeMillis() / 1000, kind = 3,
                tags = tags.captured, content = "", sig = "",
            ).also { signed.add(it) }
        }
        val npubB = HavenBridge.encodeNpub(importedB)!!
        // What an older config carries: the imported account is both an
        // account and whitelisted (kept because the device holds its key).
        val config = HavenConfig(
            ownerNpub = lockA.npub,
            ownerHexKey = throwaway(), // a key is stored: not a read-only account
            accountNpubs = listOf(npubB),
            whitelistedNpubs = listOf(npubB),
        )
        val store = mockk<ConfigStore>(relaxed = true) {
            every { this@mockk.config } returns MutableStateFlow(config)
            // FeedService watches these from the start; a mocked flow throws into whichever test runs next.
            every { activeAccountHexPubkey } returns MutableStateFlow(accountA)
            every { accountSwitches } returns MutableSharedFlow()
        }
        every { nostr.configStore } returns store
        feed = FeedService(
            appContext = mockk(relaxed = true),
            configStore = store,
            nostrService = nostr,
            feedFilterEngine = mockk(relaxed = true),
            engagementTracker = mockk(relaxed = true),
            blobNoteIndexStore = mockk(relaxed = true),
            contactManager = ContactManager,
            imageLoader = mockk(relaxed = true),
            notificationManager = notifications,
            followingBackupService = mockk(relaxed = true),
            lookupPool = mockk(relaxed = true),
            discoveryReach = mockk(relaxed = true) { every { admitted } returns com.nostrvault.data.model.DiscoveryReach.Admitted.NONE },
        )
    }

    @After
    fun tearDown() {
        // Nothing of this test may still reach Main once it is reset: that fails whichever test runs next.
        runBlocking { feed.scope.coroutineContext.job.cancelAndJoin() }
        unmockkObject(DeletedNotesStore.Companion)
        Dispatchers.resetMain()
    }

    private fun restoreOver() {
        feed._followedPubkeys.value = listOf(y)
        feed.contactListTags = listOf(listOf("p", y), listOf("t", "nostr"))
        feed.contactListContent = "old"
        feed.restoreContactList(listOf(listOf("p", x)), "backup")
    }

    private fun assertNotRestored(message: String) {
        verify(timeout = 5_000, exactly = 1) { notifications.showError(message, any(), any()) }
        assertEquals(listOf(y), feed.followedPubkeys.value)
        assertEquals(listOf(listOf("p", y), listOf("t", "nostr")), feed.contactListTags)
        assertEquals("old", feed.contactListContent)
    }

    @Test
    fun `relays that don't answer put the old list back and say so`() {
        coEvery { nostr.lookupNewestReplaceable(3, accountA, any(), any(), any()) } returns
            NostrService.ReplaceableLookup(null, asked = 3, answered = 0)
        restoreOver()
        assertNotRestored(restoreFailedMessage(FollowPublishFailure.NoneAnswered))
        assertTrue(signed.isEmpty())
    }

    @Test
    fun `a signer that refuses puts the old list back and says so`() {
        coEvery { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), any()) } returns null
        restoreOver()
        assertNotRestored(restoreFailedMessage(FollowPublishFailure.SignerDidNotSign))
    }

    @Test
    fun `a list every relay refuses is put back and the person told`() {
        every { nostr.postEvent(any(), any()) } answers { secondArg<((BroadcastTally.Outcome) -> Unit)?>()?.invoke(BroadcastTally.Outcome.REFUSED) }
        restoreOver()
        verify(timeout = 5_000, exactly = 1) { notifications.showError(restoreFailedMessage(FollowPublishFailure.AllRefused), any(), any()) }
    }

    @Test
    fun `an account switch before signing is said`() {
        coEvery { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), any()) } throws PostingAccount.AccountChangedException()
        restoreOver()
        verify(timeout = 5_000, exactly = 1) { notifications.showError(RESTORE_ACCOUNT_CHANGED, any(), any()) }
    }

    @Test
    fun `a restore that goes out says nothing and shows the restored list`() {
        restoreOver()
        coVerify(timeout = 5_000) { nostr.postEvent(any(), any()) }
        assertEquals(listOf(x), signed.last().tags.filter { it[0] == "p" }.map { it[1] })
        assertEquals(listOf(x), feed.followedPubkeys.value)
        verify(exactly = 0) { notifications.showError(any(), any(), any()) }
    }

    @Test
    fun `the message names the restore`() {
        assertTrue(restoreFailedMessage(null).startsWith("Couldn't restore your follow list"))
        assertEquals("Couldn't follow, try again", followFailedMessage(true))
        assertEquals("Couldn't unfollow, try again", followFailedMessage(false))
    }

    private val z = throwaway()
    private val everyone = setOf("wss://own.example", "wss://own2.example", "wss://purplepag.es")
    private val real by lazy { NostrEvent("a".repeat(64), accountA, 1000, 3, listOf(listOf("p", y)), "", "") }

    private fun relaysHold(list: NostrEvent) = coEvery { nostr.lookupNewestReplaceable(3, accountA, any(), any(), any()) } returns
        NostrService.ReplaceableLookup(list, asked = 3, answered = 3, answeredBy = everyone, from = setOf("wss://own.example"))

    /** Restores, gets [first] back [afterMs] later, then follows [z]; the list that follow published. */
    private fun followAfterRestore(first: BroadcastTally.Outcome, afterMs: Long, meanwhile: () -> Unit = {}): List<String> {
        relaysHold(real)
        val outcomes = java.util.concurrent.ConcurrentLinkedQueue(listOf(first))
        every { nostr.postEvent(any(), any()) } answers {
            val answer = secondArg<((BroadcastTally.Outcome) -> Unit)?>()
            val outcome = outcomes.poll() ?: BroadcastTally.Outcome.ACCEPTED
            if (afterMs == 0L) answer?.invoke(outcome) else Thread { Thread.sleep(afterMs); answer?.invoke(outcome) }.start()
        }
        feed._hasAttemptedContactLoad.value = true
        feed.contactListConfirmed = true
        restoreOver()
        Thread.sleep(afterMs + 500)
        if (first == BroadcastTally.Outcome.REFUSED) assertNotRestored(restoreFailedMessage(FollowPublishFailure.AllRefused))
        meanwhile()
        feed.followUser(z)
        val until = System.currentTimeMillis() + 5_000
        while (signed.size < 2) { check(System.currentTimeMillis() < until) { "no follow signed" }; Thread.sleep(10) }
        return signed.last().tags.filter { it[0] == "p" }.map { it[1] }
    }

    @Test
    fun `a follow after a refused restore keeps the real list`() {
        assertEquals(listOf(y, z), followAfterRestore(BroadcastTally.Outcome.REFUSED, afterMs = 300))
    }

    @Test
    fun `also when the refusal comes at once`() {
        assertEquals(listOf(y, z), followAfterRestore(BroadcastTally.Outcome.REFUSED, afterMs = 0))
    }

    @Test
    fun `also when the vault's own relay still holds the refused list`() {
        assertEquals(listOf(y, z), followAfterRestore(BroadcastTally.Outcome.REFUSED, afterMs = 300) { relaysHold(signed.last()) })
        // Dated after it, or that relay would keep it.
        coVerify { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), signed.first().createdAt + 1) }
    }

    @Test
    fun `a follow after a restore that went out builds on it`() {
        assertEquals(listOf(x, z), followAfterRestore(BroadcastTally.Outcome.ACCEPTED, afterMs = 300))
    }

    @Test
    fun `two refused edits in a row go back to the list before both`() {
        fun copy(at: Long) = ContactManager.ListCopy("me", listOf(listOf("p", "$at")), "", at)
        val lists = RefusedLists()
        lists.refused(copy(3), copy(2))
        assertEquals(copy(2), lists.settled(copy(3)))
        lists.refused(copy(2), copy(1))
        assertEquals(copy(1), lists.settled(copy(3)))
        assertEquals(copy(4), lists.settled(copy(4)))
        assertEquals(null, lists.settled(null))
    }
}
