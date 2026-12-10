package com.nostrvault.ui.screens

import android.net.Uri
import com.nostrvault.data.model.QueuedMediaPost
import io.mockk.mockk
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The composer's draft model: where a picked photo's link goes, and what the preview posts. */
class ComposeNoteDraftTest {
    private fun photo(id: String, hosted: String? = null) =
        Attachment(id = id, uri = mockk<Uri>(relaxed = true), mimeType = "image/jpeg", hostedUrl = hosted)

    private val me = "a".repeat(64)
    private fun done(url: String?, preExisting: Boolean = false, signer: String? = me) =
        ComposeNoteUpload.Done(QueuedMediaPost.Media(sha256 = "x", mimeType = "image/jpeg", url = url), preExisting = preExisting, signer = signer)

    @Test fun cursorInsideTheTextPlacesThePhoto() {
        assertEquals(5, ComposeNoteDraft.anchorFor("hello world", 5))
        assertEquals(0, ComposeNoteDraft.anchorFor("hello", 0))
    }

    /** At the end, or with no cursor at all, the photo is not placed and goes at the end as before. */
    @Test fun cursorAtTheEndOrNoneLeavesThePhotoUnplaced() {
        assertNull(ComposeNoteDraft.anchorFor("hello", 5))
        assertNull(ComposeNoteDraft.anchorFor("", 0))
        assertNull(ComposeNoteDraft.anchorFor("hello", null))
        assertNull(ComposeNoteDraft.anchorFor("hello", -1))
    }

    @Test fun typingBeforeTheSpotMovesItAlong() {
        assertEquals(5, ComposeNoteDraft.shift("abcd", "XYZabcd", 2))
    }

    @Test fun typingAfterTheSpotLeavesIt() {
        assertEquals(2, ComposeNoteDraft.shift("abcd", "abcdXYZ", 2))
        assertEquals(2, ComposeNoteDraft.shift("abcd", "abcXd", 2))
    }

    /** Typed right at the spot: the photo stays where the cursor was when it was picked. */
    @Test fun typingAtTheSpotGoesAfterThePhoto() {
        assertEquals(2, ComposeNoteDraft.shift("abcd", "abXYcd", 2))
    }

    @Test fun deletingAroundTheSpotPullsItToTheCut() {
        assertEquals(1, ComposeNoteDraft.shift("abcdef", "af", 3))
        assertEquals(0, ComposeNoteDraft.shift("abcdef", "", 3))
    }

    @Test fun linkGoesOnItsOwnLine() {
        assertEquals("Look\nhttps://x/1.jpg\nhere", ComposeNoteDraft.insertLink("Lookhere", 4, "https://x/1.jpg").first)
        assertEquals("Look\nhttps://x/1.jpg\nhere", ComposeNoteDraft.insertLink("Look\nhere", 5, "https://x/1.jpg").first)
        assertEquals("https://x/1.jpg\nhi", ComposeNoteDraft.insertLink("hi", 0, "https://x/1.jpg").first)
    }

    @Test fun insertReportsTheRunSoACursorCanMove() {
        val (_, at, length) = ComposeNoteDraft.insertLink("Lookhere", 4, "u")
        assertEquals(4, at)
        assertEquals(3, length) // "\nu\n"
    }

    @Test fun removingAPhotoTakesItsLineOut() {
        val placed = ComposeNoteDraft.insertLink("Lookhere", 4, "https://x/1.jpg").first
        assertEquals("Look\nhere", ComposeNoteDraft.removeLink(placed, "https://x/1.jpg"))
        assertEquals("unchanged", ComposeNoteDraft.removeLink("unchanged", "https://x/1.jpg"))
    }

    @Test fun linksNotInTheTextGoAtTheEnd() {
        assertEquals("hi\nhttps://a\nhttps://b", ComposeNoteDraft.withLinksAtEnd("hi", listOf("https://a", "https://b")))
        assertEquals("hi\nhttps://a\nthere\nhttps://b", ComposeNoteDraft.withLinksAtEnd("hi\nhttps://a\nthere", listOf("https://a", "https://b")))
    }

    /** The queue appends every link itself, as it always has, so placed ones come out of its body. */
    @Test fun queueBodyHasNoPlacedLinks() {
        assertEquals("hi\nthere", ComposeNoteDraft.withoutLinks("hi\nhttps://a\nthere", listOf("https://a")))
    }

    @Test fun previewShowsUploadedLinksAndLeavesOutRunningOnes() {
        val draft = ComposeNoteDraft(
            text = "Look\nhttps://x/1.jpg\nhere ",
            attachments = listOf(photo("1"), photo("2"), photo("3"), photo("4", hosted = "https://h/4.jpg")),
            uploads = mapOf("1" to done("https://x/1.jpg"), "2" to ComposeNoteUpload.Sending(0.5f), "3" to done(null)),
        )
        assertEquals("Look\nhttps://x/1.jpg\nhere\nhttps://h/4.jpg", draft.previewBody())
        assertEquals(1, draft.unfinished)
    }

    @Test fun failedCountsAsFinishedForTheWaitButNotAsALink() {
        val draft = ComposeNoteDraft(
            text = "x",
            attachments = listOf(photo("1")),
            uploads = mapOf("1" to ComposeNoteUpload.Failed("no")),
        )
        assertEquals(0, draft.unfinished)
        assertEquals("x", draft.previewBody())
    }

    @Test fun removingAPhotoTakesOutItsOwnLink() {
        val draft = ComposeNoteDraft(
            text = "a\nhttps://x/1.jpg\nb",
            attachments = listOf(photo("1"), photo("2")),
            uploads = mapOf("1" to done("https://x/1.jpg"), "2" to done("https://x/2.jpg")),
        )
        assertEquals("https://x/1.jpg", draft.linkToRemove("1"))
    }

    /** The same picture picked twice shares one link: removing one copy keeps it for the other. */
    @Test fun removingOneOfTwoCopiesKeepsTheSharedLink() {
        val draft = ComposeNoteDraft(
            text = "a\nhttps://x/1.jpg\nb",
            attachments = listOf(photo("1"), photo("2")),
            uploads = mapOf("1" to done("https://x/1.jpg"), "2" to done("https://x/1.jpg")),
        )
        assertNull(draft.linkToRemove("2"))
    }

    @Test fun relayPickedMediaAndUnfinishedUploadsHaveNoLinkToRemove() {
        val draft = ComposeNoteDraft(
            attachments = listOf(photo("1", hosted = "https://h/1.jpg"), photo("2")),
            uploads = mapOf("2" to ComposeNoteUpload.Sending(0.3f)),
        )
        assertNull(draft.linkToRemove("1"))
        assertNull(draft.linkToRemove("2"))
    }

    @Test fun removedFreshUploadIsDeleted() {
        val draft = ComposeNoteDraft(attachments = listOf(photo("1")), uploads = mapOf("1" to done("https://x/1.jpg")))
        assertEquals("https://x/1.jpg", draft.uploadToDelete("1", me)?.url)
    }

    /** Already in the vault before this pick (an earlier post may show it): never deleted. */
    @Test fun aBlobThatWasAlreadyThereIsNeverDeleted() {
        val draft = ComposeNoteDraft(attachments = listOf(photo("1")), uploads = mapOf("1" to done("https://x/1.jpg", preExisting = true)))
        assertNull(draft.uploadToDelete("1", me))
        assertEquals(emptyList<String>(), draft.unusedUploads("", me).map { it.url })
    }

    @Test fun aSharedBlobIsKeptForTheOtherCopy() {
        val draft = ComposeNoteDraft(
            attachments = listOf(photo("1"), photo("2")),
            uploads = mapOf("1" to done("https://x/1.jpg"), "2" to done("https://x/1.jpg")),
        )
        assertNull(draft.uploadToDelete("2", me))
    }

    /** Closing unsent: uploads whose link a kept draft holds stay; the rest come off the servers. */
    @Test fun closingDeletesOnlyWhatTheKeptTextDoesNotUse() {
        val draft = ComposeNoteDraft(
            attachments = listOf(photo("1"), photo("2"), photo("3")),
            uploads = mapOf("1" to done("https://x/1.jpg"), "2" to done("https://x/2.jpg"), "3" to done(null)),
        )
        assertEquals(listOf("https://x/2.jpg"), draft.unusedUploads("hi\nhttps://x/1.jpg", me).map { it.url })
        assertEquals(listOf("https://x/1.jpg", "https://x/2.jpg"), draft.unusedUploads("", me).map { it.url })
    }

    /** Only the account that uploaded a blob can sign its delete: none while another account is active. */
    @Test fun nothingIsDeletedWhileAnotherAccountIsActive() {
        val draft = ComposeNoteDraft(
            text = "",
            attachments = listOf(photo("1")),
            uploads = mapOf("1" to done("https://x/1.jpg", signer = "b".repeat(64))),
        )
        assertNull(draft.uploadToDelete("1", me))
        assertEquals(emptyList<String>(), draft.unusedUploads("", me).map { it.url })
        assertEquals("https://x/1.jpg", draft.uploadToDelete("1", "b".repeat(64))?.url)
    }

    @Test fun needsReuploadOnlyForAnotherSigner() {
        assertEquals(false, done("https://x/1.jpg").needsReupload(me))
        assertEquals(true, done("https://x/1.jpg", signer = "b".repeat(64)).needsReupload(me))
        assertEquals(true, done("https://x/1.jpg", signer = null).needsReupload(me))
        assertEquals(false, done(null, signer = "b".repeat(64)).needsReupload(me))
    }

    // The media organizer's order rule (plan NV_MEDIA_UPLOADER_PLAN_2026_12_10 §2, vectors 1-6):
    // the strip shows the post order, and the post order is the strip.

    private fun ComposeNoteDraft.ids() = inPostOrder().map { it.id }
    private fun ComposeNoteDraft.after(m: ComposeNoteDraft.Reordered) = copy(text = m.text, attachments = m.attachments, anchors = m.anchors)

    /** 1. Three picked into an empty box: 1-2-3; drag 3 to the front and the note ends 3, 1, 2. */
    @Test fun vector1DragTheLastToTheFront() {
        val draft = ComposeNoteDraft(
            attachments = listOf(photo("1"), photo("2"), photo("3")),
            uploads = (1..3).associate { "$it" to done("https://x/$it.jpg") },
        )
        assertEquals(listOf("1", "2", "3"), draft.ids())
        assertEquals("https://x/1.jpg\nhttps://x/2.jpg\nhttps://x/3.jpg", draft.previewBody())
        val moved = draft.after(draft.move(2, 0))
        assertEquals(listOf("3", "1", "2"), moved.ids())
        assertEquals("https://x/3.jpg\nhttps://x/1.jpg\nhttps://x/2.jpg", moved.previewBody())
    }

    /** 2. Two placed links swap places; the words stay where they are. */
    @Test fun vector2SwapLeavesTheWords() {
        val draft = ComposeNoteDraft(
            text = "Hello\nhttps://x/A\nworld\nhttps://x/B",
            attachments = listOf(photo("A"), photo("B")),
            uploads = mapOf("A" to done("https://x/A"), "B" to done("https://x/B")),
        )
        val m = draft.move(1, 0)
        assertEquals("Hello\nhttps://x/B\nworld\nhttps://x/A", m.text)
        assertEquals(listOf("B", "A"), m.attachments.map { it.id })
    }

    /** 3. A placed mid-text, B at the end: B dragged before A takes A's spot, A goes to the end. */
    @Test fun vector3TrailingTakesThePlacedSpot() {
        val draft = ComposeNoteDraft(
            text = "Look\nhttps://x/A\nhere",
            attachments = listOf(photo("A"), photo("B")),
            uploads = mapOf("A" to done("https://x/A"), "B" to done("https://x/B")),
        )
        val moved = draft.after(draft.move(1, 0))
        assertEquals("Look\nhttps://x/B\nhere", moved.text)
        assertEquals(listOf("B", "A"), moved.ids())
        assertEquals("Look\nhttps://x/B\nhere\nhttps://x/A", moved.previewBody())
    }

    /** 4. B still uploading: its spot moves with it, and its link lands there. */
    @Test fun vector4ReorderWhileUploading() {
        val draft = ComposeNoteDraft(
            text = "Hello\nhttps://x/A\nworld\n",
            attachments = listOf(photo("A"), photo("B")),
            uploads = mapOf("A" to done("https://x/A"), "B" to ComposeNoteUpload.Sending(0.4f)),
            anchors = mapOf("B" to "Hello\nhttps://x/A\nworld\n".length - 1),
        )
        val moved = draft.after(draft.move(1, 0))
        assertEquals(listOf("B", "A"), moved.ids())
        assertEquals(mapOf("B" to 6), moved.anchors)
        val (text, _) = moved.place("B", "https://x/B")!!
        assertEquals("Hello\nhttps://x/B\nworld\nhttps://x/A\n", text)
    }

    /** 5. The text moved the links (cut and paste): the strip follows the text. */
    @Test fun vector5StripFollowsTheText() {
        val draft = ComposeNoteDraft(
            text = "https://x/2\nhi\nhttps://x/1",
            attachments = listOf(photo("1"), photo("2"), photo("3")),
            uploads = (1..3).associate { "$it" to done("https://x/$it") },
        )
        assertEquals(listOf("2", "1", "3"), draft.ids())
    }

    /** 6. The middle one removed: the others keep their order and its line goes. */
    @Test fun vector6RemoveTheMiddle() {
        val draft = ComposeNoteDraft(
            text = "a\nhttps://x/1\nhttps://x/2\nhttps://x/3",
            attachments = listOf(photo("1"), photo("2"), photo("3")),
            uploads = (1..3).associate { "$it" to done("https://x/$it") },
        )
        val text = ComposeNoteDraft.removeLink(draft.text, draft.linkToRemove("2")!!)
        val left = draft.copy(text = text, attachments = draft.attachments.filter { it.id != "2" })
        assertEquals("a\nhttps://x/1\nhttps://x/3", text)
        assertEquals(listOf("1", "3"), left.ids())
    }

    /** Three picked together at one spot land in strip order, not each in front of the last. */
    @Test fun photosPickedTogetherLandInStripOrder() {
        var draft = ComposeNoteDraft(
            text = "Look here",
            attachments = listOf(photo("1"), photo("2"), photo("3")),
            anchors = mapOf("1" to 4, "2" to 4, "3" to 4),
        )
        for (id in listOf("1", "2", "3")) {
            val (text, anchors) = draft.place(id, "https://x/$id")!!
            draft = draft.copy(text = text, anchors = anchors, uploads = draft.uploads + (id to done("https://x/$id")))
        }
        assertEquals("Look\nhttps://x/1\nhttps://x/2\nhttps://x/3\n here", draft.text)
        assertEquals(listOf("1", "2", "3"), draft.ids())
    }

    /** A spot still waiting sorts before a link at the same offset: its link goes in in front. */
    @Test fun aWaitingSpotSortsBeforeALinkAtTheSameOffset() {
        val draft = ComposeNoteDraft(
            text = "https://x/1\nhi",
            attachments = listOf(photo("1"), photo("2")),
            uploads = mapOf("1" to done("https://x/1"), "2" to ComposeNoteUpload.Sending(0.1f)),
            anchors = mapOf("2" to 0),
        )
        assertEquals(listOf("2", "1"), draft.ids())
    }

    /** Relay media dragged into a placed spot gets its link there, and removing it takes that line out. */
    @Test fun relayMediaMovedIntoTheTextIsTakenOutOnRemove() {
        val draft = ComposeNoteDraft(
            text = "Look\nhttps://x/A\nhere",
            attachments = listOf(photo("A"), photo("H", hosted = "https://h/H.jpg")),
            uploads = mapOf("A" to done("https://x/A")),
        )
        val moved = draft.after(draft.move(1, 0))
        assertEquals("Look\nhttps://h/H.jpg\nhere", moved.text)
        assertEquals("https://h/H.jpg", moved.linkToRemove("H"))
    }

    @Test fun aMoveOutOfRangeChangesNothing() {
        val draft = ComposeNoteDraft(text = "hi", attachments = listOf(photo("1"), photo("2")))
        val m = draft.move(0, 5)
        assertEquals("hi", m.text)
        assertEquals(listOf("1", "2"), m.attachments.map { it.id })
    }

    /** A link that is the start of another never claims the other's spot (Tron's web #3476 vector). */
    @Test fun aLinkThatPrefixesAnotherKeepsItsOwnSpot() {
        val p = "https://b/abc"
        val q = "https://b/abc.mp4"
        val draft = ComposeNoteDraft(
            text = "t\n$q\n$p",
            attachments = listOf(photo("P"), photo("Q")),
            uploads = mapOf("P" to done(p), "Q" to done(q)),
        )
        assertEquals(listOf("Q", "P"), draft.ids())
        val m = draft.move(1, 0)
        assertEquals("t\n$p\n$q", m.text)
        assertEquals(listOf("P", "Q"), m.attachments.map { it.id })
    }
}
