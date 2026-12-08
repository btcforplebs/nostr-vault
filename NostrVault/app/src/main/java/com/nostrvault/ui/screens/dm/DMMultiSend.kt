package com.nostrvault.ui.screens.dm

import android.content.Context
import android.net.Uri
import com.nostrvault.service.BlossomService
import com.nostrvault.service.DMFileSend
import com.nostrvault.service.DMService
import com.nostrvault.service.MediaPrivacy
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Sends a NIP-17 DM's words and photos (Apple DMThreadView.sendLocked): the words first as a
 * kind 14, then each photo or video locked as its own kind 15 ([DMLockedPhoto], [DMLockedVideo]),
 * one after another in the order picked, each dated a second after the one before
 * ([DMMultiAttach.nextStamp]). One that fails is reported through [onFailed] and the rest still go;
 * words that fail throw before any photo goes.
 */
internal object DMMultiSend {
    suspend fun run(
        context: Context,
        text: String,
        items: List<DMPickedItem<Uri>>,
        recipient: String,
        blossom: BlossomService,
        dmService: DMService,
        /** False once the account switched: nothing more goes out. */
        stillOk: () -> Boolean = { true },
        onWordsSent: () -> Unit = {},
        onProgress: (String?) -> Unit = {},
        onSent: (DMPickedItem<Uri>) -> Unit = {},
        onFailed: (DMPickedItem<Uri>, String) -> Unit = { _, _ -> },
        /** The rumor id being replied to (DMReply): the first message that goes out carries it. */
        replyTo: String? = null,
    ): Int {
        var reply = replyTo
        var last: Long? = null
        if (text.isNotEmpty()) {
            if (!stillOk()) return items.size
            dmService.sendMessage(recipient, text, false, replyTo = reply)
            reply = null
            onWordsSent()
            last = now()
        }
        var failed = 0
        for ((index, item) in items.withIndex()) {
            onProgress(DMMultiAttach.progress(index, items.size))
            try {
                val uri = item.media
                val file = if (DMLockedPhoto.isVideo(context, uri)) DMLockedVideo.prepare(context, uri, blossom)
                else DMLockedPhoto.prepare(context, uri, blossom)
                if (!stillOk()) return items.size - index
                val stamp = DMMultiAttach.nextStamp(now(), last)
                last = stamp
                dmService.sendMessage(recipient, "", false, DMFileSend(file, stamp), replyTo = reply)
                reply = null
                onSent(item)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failed++
                onFailed(item, DMSendFailure.message(e))
            }
        }
        onProgress(null)
        return failed
    }

    private fun now() = System.currentTimeMillis() / 1000

    /**
     * NIP-04 has no file message: the photo or video is uploaded as it is (a GIF keeps only its
     * frames, nothing keeps where it was taken) and its link goes in the text. Null when it failed.
     */
    suspend fun legacyLink(context: Context, uri: Uri, blossom: BlossomService): String? = withContext(Dispatchers.IO) {
        try {
            val input = context.contentResolver.openInputStream(uri) ?: return@withContext null
            val tempFile = File.createTempFile("dm_upload_", ".tmp", context.cacheDir)
            tempFile.outputStream().use { out -> input.use { it.copyTo(out) } }
            val contentType = context.contentResolver.getType(uri)
                ?: DMPastedImage.mimeType(uri)
                ?: "image/jpeg"
            if (stripGifInPlace(tempFile) == false || !MediaPrivacy.removeLocation(tempFile, contentType)) {
                tempFile.delete()
                return@withContext null
            }
            val sha256 = blossom.computeSHA256(tempFile)
            val url = blossom.uploadAndMirror(tempFile, sha256, contentType, toHomeVault = false)
            tempFile.delete()
            // A video's link carries its extension, so the other app shows a video.
            if (url != null && DMVideo.isVideoMime(contentType)) DMAttachment.videoLink(url, DMVideo.extension(contentType)) else url
        } catch (_: Exception) {
            null
        }
    }
}
