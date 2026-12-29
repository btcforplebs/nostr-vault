package com.nostrvault.ui.screens

import android.net.Uri
import com.nostrvault.data.model.MediaUploadOutcomeMessage
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.data.model.QueuedMediaPost
import com.nostrvault.data.model.ServerRefusal
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Uploads start on pick, run one at a time in order, cancel on remove, and Post waits on them. */
@OptIn(ExperimentalCoroutinesApi::class)
class ComposeNoteUploadsTest {
    private fun photo(id: String, hosted: String? = null) =
        Attachment(id = id, uri = mockk<Uri>(relaxed = true), mimeType = "image/jpeg", hostedUrl = hosted)

    private fun media(id: String, url: String? = "https://x/$id.jpg") =
        QueuedMediaPost.Media(sha256 = id, mimeType = "image/jpeg", url = url)

    private val me = PostingAccount.Lock("npub1me", "a".repeat(64))
    private val other = PostingAccount.Lock("npub1other", "b".repeat(64))
    private var activeLock = me
    private val active: () -> PostingAccount.Lock = { activeLock }

    private val hosted: (Attachment) -> QueuedMediaPost.Media = { QueuedMediaPost.Media(sha256 = it.sha256, mimeType = null, url = it.hostedUrl) }

    @Test fun uploadsOneAtATimeInPickedOrder() = runTest {
        val log = mutableListOf<String>()
        val gates = mapOf("1" to CompletableDeferred<Unit>(), "2" to CompletableDeferred())
        val uploads = ComposeNoteUploads(this, { a, _, _, _ ->
            log += "start ${a.id}"
            gates.getValue(a.id).await()
            log += "end ${a.id}"
            ComposeNoteUpload.Done(media(a.id))
        }, active, hosted)
        uploads.start(photo("1"))
        uploads.start(photo("2"))
        advanceUntilIdle()
        assertEquals(listOf("start 1"), log)
        assertTrue(uploads.states.value["2"] is ComposeNoteUpload.Waiting)
        gates.getValue("1").complete(Unit)
        advanceUntilIdle()
        assertEquals(listOf("start 1", "end 1", "start 2"), log)
        gates.getValue("2").complete(Unit)
        advanceUntilIdle()
        assertTrue(uploads.states.value["2"] is ComposeNoteUpload.Done)
    }

    /** A pick never skips the outside servers: one offline pick must not make later picks device-only. */
    @Test fun picksNeverSkipTheOutsideServers() = runTest {
        val skipped = mutableListOf<Boolean>()
        val uploads = ComposeNoteUploads(this, { a, skip, _, _ ->
            skipped += skip
            ComposeNoteUpload.Done(media(a.id, url = null), unreachable = listOf("https://down"))
        }, active, hosted)
        uploads.start(photo("1"))
        uploads.start(photo("2"))
        advanceUntilIdle()
        assertEquals(listOf(false, false), skipped)
    }

    /**
     * At Post, what is only on this device is tried again, and as the old
     * loop did, once one try finds every server down the rest of that Post
     * skips them. The next Post starts fresh.
     */
    @Test fun postRetriesDeviceOnlyUploadsWithTheServersDownRulePerPost() = runTest {
        val calls = mutableListOf<Pair<String, Boolean>>()
        var online = false
        val uploads = ComposeNoteUploads(this, { a, skip, _, _ ->
            calls += a.id to skip
            if (online && !skip) ComposeNoteUpload.Done(media(a.id))
            else ComposeNoteUpload.Done(media(a.id, url = null), unreachable = listOf("https://down"))
        }, active, hosted)
        val photos = listOf(photo("1"), photo("2"))
        photos.forEach { uploads.start(it) }
        advanceUntilIdle()
        calls.clear()
        val first = uploads.await(photos, me) as ComposeNoteViewModel.AttachmentUploadResult.Done
        assertEquals(listOf("1" to false, "2" to true), calls)
        assertEquals(listOf("https://down"), first.unreachableServers)
        calls.clear()
        online = true
        val second = uploads.await(photos, me) as ComposeNoteViewModel.AttachmentUploadResult.Done
        assertEquals(listOf("1" to false, "2" to false), calls)
        assertEquals(listOf("https://x/1.jpg", "https://x/2.jpg"), second.media.map { it.url })
        assertTrue(second.unreachableServers.isEmpty())
    }

    @Test fun removingAPhotoCancelsItsUpload() = runTest {
        val gate = CompletableDeferred<Unit>()
        var landed: String? = null
        val uploads = ComposeNoteUploads(this, { a, _, _, _ -> gate.await(); ComposeNoteUpload.Done(media(a.id)) }, active, hosted)
        uploads.onDone = { a, _ -> landed = a.id }
        uploads.start(photo("1"))
        advanceUntilIdle()
        uploads.cancel("1")
        gate.complete(Unit)
        advanceUntilIdle()
        assertEquals(null, landed)
        assertTrue("1" !in uploads.states.value)
    }

    @Test fun postWaitsForUnfinishedUploadsAndKeepsOrder() = runTest {
        val gate = CompletableDeferred<Unit>()
        val uploads = ComposeNoteUploads(this, { a, _, _, _ ->
            if (a.id == "2") gate.await()
            ComposeNoteUpload.Done(media(a.id))
        }, active, hosted)
        val photos = listOf(photo("1"), photo("2"), photo("3", hosted = "https://h/3.jpg"))
        photos.forEach { uploads.start(it) }
        val result = async { uploads.await(photos, me) }
        advanceUntilIdle()
        assertTrue(!result.isCompleted)
        gate.complete(Unit)
        advanceUntilIdle()
        val done = result.await() as ComposeNoteViewModel.AttachmentUploadResult.Done
        assertEquals(listOf("https://x/1.jpg", "https://x/2.jpg", "https://h/3.jpg"), done.media.map { it.url })
    }

    /** A failed upload is tried once more at Post, as it would have been when Post did all the uploading. */
    @Test fun postRetriesAFailedUploadOnce() = runTest {
        var tries = 0
        val uploads = ComposeNoteUploads(this, { a, _, _, _ ->
            tries++
            if (tries == 1) ComposeNoteUpload.Failed(MediaUploadOutcomeMessage.NOT_SAVED_ON_DEVICE) else ComposeNoteUpload.Done(media(a.id))
        }, active, hosted)
        uploads.start(photo("1"))
        advanceUntilIdle()
        assertTrue(uploads.states.value["1"] is ComposeNoteUpload.Failed)
        val result = uploads.await(listOf(photo("1")), me)
        assertTrue(result is ComposeNoteViewModel.AttachmentUploadResult.Done)
        assertEquals(2, tries)
    }

    @Test fun aSecondFailureStopsThePostWithItsMessage() = runTest {
        val uploads = ComposeNoteUploads(this, { _, _, _, _ -> ComposeNoteUpload.Failed("nope") }, active, hosted)
        uploads.start(photo("1"))
        advanceUntilIdle()
        assertEquals(ComposeNoteViewModel.AttachmentUploadResult.Failed("nope"), uploads.await(listOf(photo("1")), me))
    }

    /** The composer writes no ALT text (organizer, 2026-12-10): none reaches the post. */
    @Test fun noAltReachesThePost() = runTest {
        val uploads = ComposeNoteUploads(this, { a, _, _, _ -> ComposeNoteUpload.Done(media(a.id)) }, active, hosted)
        uploads.start(photo("1"))
        advanceUntilIdle()
        val done = uploads.await(listOf(photo("1")), me) as ComposeNoteViewModel.AttachmentUploadResult.Done
        assertEquals(null, done.media.single().alt)
    }

    @Test fun progressShowsWhileSending() = runTest {
        val gate = CompletableDeferred<Unit>()
        val uploads = ComposeNoteUploads(this, { a, _, _, progress -> progress(0.4f); gate.await(); ComposeNoteUpload.Done(media(a.id)) }, active, hosted)
        uploads.start(photo("1"))
        advanceUntilIdle()
        assertEquals(ComposeNoteUpload.Sending(0.4f), uploads.states.value["1"])
        gate.complete(Unit)
        advanceUntilIdle()
    }

    /** A pick is signed by the account active then. */
    @Test fun aPickIsSignedByTheActiveAccount() = runTest {
        val signers = mutableListOf<String>()
        val uploads = ComposeNoteUploads(this, { a, _, signAs, _ ->
            signers += signAs.hex
            ComposeNoteUpload.Done(media(a.id), signer = signAs.hex)
        }, active, hosted)
        activeLock = other
        uploads.start(photo("1"))
        advanceUntilIdle()
        assertEquals(listOf(other.hex), signers)
    }

    /** Picked as one account, posted as another: uploaded again as the posting account, and its new link replaces the old. */
    @Test fun postUploadsAgainAsThePostingAccount() = runTest {
        val signers = mutableListOf<String>()
        val uploads = ComposeNoteUploads(this, { a, _, signAs, _ ->
            signers += signAs.hex
            ComposeNoteUpload.Done(media(a.id, url = "https://x/${a.id}-${signAs.hex.take(1)}.jpg"), signer = signAs.hex)
        }, active, hosted)
        val relinked = mutableListOf<Pair<String, String?>>()
        uploads.onRelink = { old, new -> relinked += old to new }
        activeLock = other
        uploads.start(photo("1"))
        advanceUntilIdle()
        val done = uploads.await(listOf(photo("1")), me) as ComposeNoteViewModel.AttachmentUploadResult.Done
        assertEquals(listOf(other.hex, me.hex), signers)
        assertEquals(listOf("https://x/1-a.jpg"), done.media.map { it.url })
        assertEquals(listOf("https://x/1-b.jpg" to "https://x/1-a.jpg"), relinked)
    }

    /** Signed by the posting account already: nothing goes up twice. */
    @Test fun postKeepsAnUploadThePostingAccountSigned() = runTest {
        var calls = 0
        val uploads = ComposeNoteUploads(this, { a, _, signAs, _ ->
            calls++
            ComposeNoteUpload.Done(media(a.id), signer = signAs.hex)
        }, active, hosted)
        uploads.start(photo("1"))
        advanceUntilIdle()
        uploads.await(listOf(photo("1")), me)
        assertEquals(1, calls)
    }

    /**
     * Tron's case (#1517): picked as the owner (link placed in the text),
     * posted as B while the servers are down. B's re-upload has no link, and
     * the owner's link must still leave the text, or B's queued note would
     * carry it.
     */
    @Test fun anotherAccountsLinkLeavesEvenWhenTheReuploadHasNone() = runTest {
        val uploads = ComposeNoteUploads(this, { a, _, signAs, _ ->
            if (signAs == other) ComposeNoteUpload.Done(media(a.id, url = "https://vault.owner.example/${a.id}"), signer = signAs.hex)
            else ComposeNoteUpload.Done(media(a.id, url = null), unreachable = listOf("https://down"), signer = signAs.hex)
        }, active, hosted)
        val relinked = mutableListOf<Pair<String, String?>>()
        uploads.onRelink = { old, new -> relinked += old to new }
        activeLock = other
        uploads.start(photo("1"))
        advanceUntilIdle()
        val done = uploads.await(listOf(photo("1")), me) as ComposeNoteViewModel.AttachmentUploadResult.Done
        assertEquals(listOf("https://vault.owner.example/1" to null), relinked)
        assertEquals(listOf<String?>(null), done.media.map { it.url })
        // What the VM then does to the text: the owner's link is gone from the body the queue gets.
        val text = ComposeNoteDraft.removeLink("Look\nhttps://vault.owner.example/1\nhere", "https://vault.owner.example/1")
        assertEquals("Look\nhere", ComposeNoteDraft.withoutLinks(text, done.media.mapNotNull { it.url }))
    }

    private fun lostBy(vararg servers: String) = servers.map { ServerRefusal(it, 404, lost = true) }

    /** Lost by every server on pick: Post says so at once instead of uploading it all again. The next Post asks again. */
    @Test fun aFileEveryServerJustLostIsNotUploadedAgainAtPost() = runTest {
        var sends = 0
        val uploads = ComposeNoteUploads(this, { a, _, signAs, _ ->
            sends++
            ComposeNoteUpload.Done(media(a.id, url = null).copy(refusedBy = lostBy("https://a", "https://b")), listOf("https://a", "https://b"), signer = signAs.hex)
        }, active, hosted, outsideServers = { listOf("https://a", "https://b") })
        uploads.start(photo("1"))
        advanceUntilIdle()
        val done = uploads.await(listOf(photo("1")), me) as ComposeNoteViewModel.AttachmentUploadResult.Done
        assertEquals(1, sends)
        assertEquals(listOf("https://a", "https://b"), done.media.single().refusedBy.map { it.server })
        uploads.await(listOf(photo("1")), me)
        assertEquals(2, sends)
    }

    /** A server that is down, new, or refused another account still gets its try; the one that lost it does not. */
    @Test fun postTriesAgainWhenAServerHasNotSaidNo() = runTest {
        val skipped = mutableListOf<List<String>>()
        val uploads = ComposeNoteUploads(this, { a, _, signAs, _ ->
            skipped += a.justRefused.map { it.server }
            ComposeNoteUpload.Done(media(a.id, url = null).copy(refusedBy = lostBy("https://a")), listOf("https://a"), signer = signAs.hex)
        }, active, hosted, outsideServers = { listOf("https://a", "https://down") })
        uploads.start(photo("1"))
        advanceUntilIdle()
        uploads.await(listOf(photo("1")), me)
        uploads.await(listOf(photo("1")), other)
        assertEquals(listOf(emptyList(), listOf("https://a"), emptyList()), skipped)
    }
}
