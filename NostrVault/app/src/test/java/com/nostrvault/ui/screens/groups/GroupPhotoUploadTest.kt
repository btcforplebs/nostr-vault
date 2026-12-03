package com.nostrvault.ui.screens.groups

import com.nostrvault.ui.screens.dm.DMAttachment
import org.junit.Assert.assertEquals
import org.junit.Test

class GroupPhotoUploadTest {
    private val sha = "ab".repeat(32)
    private val photo = GroupPhotoUpload.Photo("https://blossom.example/$sha.jpg", "image/jpeg", sha)

    @Test
    fun `the message is the words, then the photo's link on its own line`() {
        assertEquals("look\nhttps://blossom.example/$sha.jpg", GroupPhotoUpload.content("  look ", photo))
        assertEquals("https://blossom.example/$sha.jpg", GroupPhotoUpload.content("", photo))
        assertEquals("hi", GroupPhotoUpload.content(" hi ", null))
    }

    @Test
    fun `imeta names the link, its type and its hash (NIP-92)`() {
        assertEquals(listOf("imeta", "url https://blossom.example/$sha.jpg", "m image/jpeg", "x $sha"), photo.imeta())
    }

    @Test
    fun `the bubble finds the photo and keeps the words`() {
        val parts = DMAttachment.split(GroupPhotoUpload.content("look", photo))
        assertEquals(listOf(photo.url), parts.images)
        assertEquals("look", parts.text)
    }

    @Test
    fun `a link without an extension gets one, so the bubble knows it is a photo`() {
        assertEquals("https://b.example/$sha.png", DMAttachment.videoLink("https://b.example/$sha", GroupPhotoUpload.extension("image/png")))
        assertEquals("jpg", GroupPhotoUpload.extension("image/jpeg"))
    }
}
