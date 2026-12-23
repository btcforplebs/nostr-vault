package com.nostrvault.ui.screens.dm

import org.junit.Assert.assertEquals
import org.junit.Test

/** A DM photo is its Blossom URL in an ordinary message, shown as the photo (iOS DMAttachmentTests, #288). */
class DMAttachmentTest {
    private val photo = "https://blossom.primal.net/9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08.jpg"

    @Test fun sentMessageSplitsBackIntoTextAndPhoto() {
        val split = DMAttachment.split("look\n$photo")
        assertEquals("look", split.text)
        assertEquals(listOf(photo), split.images)
    }

    @Test fun photoOnlyMessageHasNoText() {
        val split = DMAttachment.split(photo)
        assertEquals("", split.text)
        assertEquals(listOf(photo), split.images)
    }

    @Test fun photoInsideASentenceKeepsTheWordsAroundIt() {
        val split = DMAttachment.split("before $photo after")
        assertEquals("before after", split.text)
        assertEquals(listOf(photo), split.images)
    }

    @Test fun gifAndQueryStringCount() {
        val gif = "https://media.example.com/abc/cat.GIF?width=200"
        assertEquals(listOf(gif), DMAttachment.split(gif).images)
    }

    @Test fun repeatsShowOnce() {
        assertEquals(listOf(photo), DMAttachment.split("$photo\n$photo").images)
    }

    @Test fun otherLinksStayAsText() {
        for (content in listOf(
            "https://example.com/page",
            "https://example.com/clip.mp4",
            "ftp://example.com/a.jpg",
            "file:///private/a.jpg",
            "see example.com/a.jpg",
        )) {
            val split = DMAttachment.split(content)
            assertEquals(content, emptyList<String>(), split.images)
            assertEquals(content, content, split.text)
        }
    }

    @Test fun plainTextIsUntouched() {
        val text = "  two\n\nlines  "
        assertEquals(text, DMAttachment.split(text).text)
    }

    // Videos (Logen 2026-11-06), as iOS DMAttachmentTests.
    private val clip = "https://blossom.primal.net/0a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f9.mp4"

    @Test fun sentVideoSplitsBackIntoTextAndVideo() {
        val split = DMAttachment.split("watch\n$clip", withVideos = true)
        assertEquals("watch", split.text)
        assertEquals(listOf(clip), split.videos)
        assertEquals(emptyList<String>(), split.images)
    }

    @Test fun photosAndVideosBothShowOnce() {
        val split = DMAttachment.split("$photo\n$clip\n$clip", withVideos = true)
        assertEquals("", split.text)
        assertEquals(listOf(photo), split.images)
        assertEquals(listOf(clip), split.videos)
    }

    @Test fun videoLinksStayTextUnlessAsked() {
        val split = DMAttachment.split(clip)
        assertEquals(clip, split.text)
        assertEquals(emptyList<String>(), split.videos)
    }

    @Test fun videoLinkAddsTheExtensionOnlyWhenMissing() {
        assertEquals("https://cdn.example.com/abc123.mov", DMAttachment.videoLink("https://cdn.example.com/abc123", "mov"))
        assertEquals(clip, DMAttachment.videoLink(clip, "mov"))
        assertEquals("https://cdn.example.com/abc123", DMAttachment.videoLink("https://cdn.example.com/abc123", ""))
    }

    @Test fun lockedPhotoLinkIsAPhoto() {
        val link = com.nostrvault.service.DMFile.fileLink("https://nostr.download/" + "a".repeat(64), "1".repeat(64), "2".repeat(24), "a".repeat(64), "image/jpeg")
        val parts = DMAttachment.split(link, withVideos = true)
        assertEquals(listOf(link), parts.images)
        assertEquals("", parts.text)
    }

    @Test fun lockedVideoLinkIsAVideo() {
        val link = com.nostrvault.service.DMFile.fileLink("https://nostr.download/" + "a".repeat(64), "1".repeat(64), "2".repeat(24), "a".repeat(64), "video/mp4")
        val parts = DMAttachment.split(link, withVideos = true)
        assertEquals(emptyList<String>(), parts.images)
        assertEquals(listOf(link), parts.videos)
        assertEquals("", parts.text)
    }

    private fun locked(mime: String?, size: Long? = null) = com.nostrvault.service.DMFile.fileLink(
        "https://nostr.download/" + "a".repeat(64), "1".repeat(64), "2".repeat(24), "a".repeat(64), mime, size = size)

    @Test fun aLockedAudioOrDocumentIsAFileNotAPhoto() {
        for (mime in listOf("audio/mpeg", "application/pdf", null)) {
            val parts = DMAttachment.split("here\n${locked(mime)}", withVideos = true)
            assertEquals("$mime", emptyList<String>(), parts.images)
            assertEquals("$mime", emptyList<String>(), parts.videos)
            assertEquals("$mime", "here", parts.text)
        }
    }

    @Test fun aFullStopOrCommaAfterAPhotoLinkGoesWithIt() {
        for (end in listOf(".", ",", "...")) {
            val split = DMAttachment.split("look $photo$end nice", withVideos = true)
            assertEquals(listOf(photo), split.images)
            assertEquals("look nice", split.text)
        }
        assertEquals(listOf(clip), DMAttachment.split("$clip.", withVideos = true).videos)
        assertEquals(listOf(locked("image/png")), DMAttachment.split(locked("image/png") + ",", withVideos = true).images)
    }

    @Test fun aFullStopAfterAnyOtherLinkStays() {
        val text = "see https://example.com/page."
        assertEquals(text, DMAttachment.split(text, withVideos = true).text)
    }
}
