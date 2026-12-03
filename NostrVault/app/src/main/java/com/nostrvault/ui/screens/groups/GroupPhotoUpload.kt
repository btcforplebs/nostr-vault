package com.nostrvault.ui.screens.groups

import android.content.Context
import android.net.Uri
import com.nostrvault.service.BlossomService
import com.nostrvault.service.MediaPrivacy
import com.nostrvault.ui.screens.dm.stripGifInPlace
import com.nostrvault.ui.screens.dm.DMAttachment
import com.nostrvault.ui.screens.dm.DMPastedImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * A photo for a group message (step 6): uploaded to your Blossom servers as it is, the same way a
 * NIP-04 DM photo goes up (DMMultiSend.legacyLink: a GIF keeps only its frames, nothing keeps
 * where it was taken). A group is read by everyone in it, so the file is not encrypted the way a
 * NIP-17 DM's is. The kind 9 carries the link in its text and a NIP-92 `imeta` tag.
 */
object GroupPhotoUpload {
    data class Photo(val url: String, val mime: String, val sha256: String) {
        /** NIP-92: what the link is, so other apps show it without fetching it first. */
        fun imeta(): List<String> = listOf("imeta", "url $url", "m $mime", "x $sha256")
    }

    suspend fun upload(context: Context, uri: Uri, blossom: BlossomService): Photo? = withContext(Dispatchers.IO) {
        val temp = File.createTempFile("group_upload_", ".tmp", context.cacheDir)
        try {
            val input = context.contentResolver.openInputStream(uri) ?: return@withContext null
            temp.outputStream().use { out -> input.use { it.copyTo(out) } }
            val mime = context.contentResolver.getType(uri) ?: DMPastedImage.mimeType(uri) ?: "image/jpeg"
            if (!mime.startsWith("image/")) return@withContext null
            if (stripGifInPlace(temp) == false || !MediaPrivacy.removeLocation(temp, mime)) return@withContext null
            val sha256 = blossom.computeSHA256(temp)
            val url = blossom.uploadAndMirror(temp, sha256, mime, toHomeVault = false) ?: return@withContext null
            // The bubble tells a photo by its extension (DMAttachment.split), so the link always has one.
            Photo(DMAttachment.videoLink(url, extension(mime)), mime, sha256)
        } catch (_: Exception) {
            null
        } finally {
            temp.delete()
        }
    }

    /** The message's text: the words, then the photo's link on its own line. */
    fun content(text: String, photo: Photo?): String =
        if (photo == null) text.trim() else listOf(text.trim(), photo.url).filter { it.isNotEmpty() }.joinToString("\n")

    fun extension(mime: String): String = when (mime.lowercase()) {
        "image/png" -> "png"
        "image/gif" -> "gif"
        "image/webp" -> "webp"
        "image/heic" -> "heic"
        "image/avif" -> "avif"
        else -> "jpg"
    }
}
