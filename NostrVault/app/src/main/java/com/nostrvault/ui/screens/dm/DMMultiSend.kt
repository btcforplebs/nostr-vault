package com.nostrvault.ui.screens.dm

import android.content.Context
import android.net.Uri
import com.nostrvault.service.BlossomService
import com.nostrvault.service.DMFileSend
import com.nostrvault.service.DMService
import com.nostrvault.service.MediaPrivacy
import com.nostrvault.ui.screens.groups.GroupMediaSender
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Sends a NIP-17 DM's words and photos (Apple DMThreadView.sendLocked): the words first as a
 * kind 14, then each photo or video locked as its own kind 15 ([DMLockedPhoto], [DMLockedVideo]),
 * one after another in the order picked, each dated a second after the one before
 * ([DMMultiAttach.nextStamp]). One that fails is reported through [onFailed] and the rest still go;
 * words that fail throw before any photo goes.
 *
 * A Vault item (the + menu's "From your Vault", [GroupMediaSender.Item.Hosted]) on a server others can
 * reach goes as its link in a message of its own; one only on this device goes locked like a picked
 * one, so a private photo never lands on a public server (Apple DMMediaSender.sendLocked).
 */
internal object DMMultiSend {
    suspend fun run(
        context: Context,
        text: String,
        items: List<DMPickedItem<GroupMediaSender.Item>>,
        recipient: String,
        blossom: BlossomService,
        dmService: DMService,
        /** False once the account switched: nothing more goes out. */
        stillOk: () -> Boolean = { true },
        /** The account it was written on: the service refuses to seal it as any other. */
        writtenAs: String? = null,
        onWordsSent: () -> Unit = {},
        onProgress: (String?) -> Unit = {},
        onSent: (DMPickedItem<GroupMediaSender.Item>) -> Unit = {},
        onFailed: (DMPickedItem<GroupMediaSender.Item>, String) -> Unit = { _, _ -> },
        /** The rumor id being replied to (DMReply): the first message that goes out carries it. */
        replyTo: String? = null,
    ): Int {
        var reply = replyTo
        var last: Long? = null
        if (text.isNotEmpty()) {
            if (!stillOk()) return items.size
            dmService.sendMessage(recipient, text, false, replyTo = reply, writtenAs = writtenAs)
            reply = null
            onWordsSent()
            last = now()
        }
        var failed = 0
        for ((index, item) in items.withIndex()) {
            if (!stillOk()) return items.size - index
            onProgress(DMMultiAttach.progress(index, items.size))
            try {
                when (val step = DMVaultSend.plan(item.media)) {
                    is DMVaultSend.Step.Link -> {
                        if (!stillOk()) return items.size - index
                        // A kind 14 is dated when it is signed: wait out the second so it sorts after the one before.
                        val stamp = DMMultiAttach.nextStamp(now(), last)
                        DMVaultSend.waitMs(System.currentTimeMillis(), stamp).takeIf { it > 0 }?.let { delay(it) }
                        last = stamp
                        dmService.sendMessage(recipient, step.url, false, replyTo = reply, writtenAs = writtenAs)
                    }
                    is DMVaultSend.Step.Lock, is DMVaultSend.Step.LockFile, is DMVaultSend.Step.FetchLock -> {
                        val file = when (step) {
                            is DMVaultSend.Step.LockFile -> locked(context, Uri.fromFile(step.file), step.video, blossom)
                            is DMVaultSend.Step.FetchLock -> fetchedLocked(context, step, blossom)
                            else -> (step as DMVaultSend.Step.Lock).uri.let { locked(context, it, DMLockedPhoto.isVideo(context, it), blossom) }
                        }
                        if (!stillOk()) return items.size - index
                        val stamp = DMMultiAttach.nextStamp(now(), last)
                        last = stamp
                        dmService.sendMessage(recipient, "", false, DMFileSend(file, stamp), replyTo = reply, writtenAs = writtenAs)
                    }
                }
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

    private suspend fun locked(context: Context, uri: Uri, video: Boolean, blossom: BlossomService) =
        if (video) DMLockedVideo.prepare(context, uri, blossom) else DMLockedPhoto.prepare(context, uri, blossom)

    /** A desktop Vault item: read from there into a temp copy, locked from it, the copy deleted after. */
    private suspend fun fetchedLocked(context: Context, step: DMVaultSend.Step.FetchLock, blossom: BlossomService) =
        withContext(Dispatchers.IO) {
            val temp = File.createTempFile("dm_vault_fetch_", ".tmp", context.cacheDir)
            try {
                GroupMediaSender.fetchCopy(step.url, step.sha256, temp)
                locked(context, Uri.fromFile(temp), step.video, blossom)
            } finally {
                temp.delete()
            }
        }

    /**
     * NIP-04 has no file message: the photo or video is uploaded as it is (a GIF keeps only its
     * frames, nothing keeps where it was taken) and its link goes in the text. Null when it failed.
     */
    suspend fun legacyLink(context: Context, item: GroupMediaSender.Item, blossom: BlossomService): String? = when (item) {
        // A Vault item is already hosted (or goes to your media servers first when only here), as in a group.
        is GroupMediaSender.Item.Hosted -> runCatching { GroupMediaSender.upload(context, item, blossom).url }.getOrNull()
        is GroupMediaSender.Item.Picked -> legacyLink(context, item.uri, blossom)
    }

    private suspend fun legacyLink(context: Context, uri: Uri, blossom: BlossomService): String? = withContext(Dispatchers.IO) {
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
