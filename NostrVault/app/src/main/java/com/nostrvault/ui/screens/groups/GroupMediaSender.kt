package com.nostrvault.ui.screens.groups

import android.content.Context
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import androidx.exifinterface.media.ExifInterface
import com.nostrvault.service.BlossomService
import com.nostrvault.service.MediaPrivacy
import com.nostrvault.ui.screens.BlossomMediaItem
import com.nostrvault.ui.screens.blobMimeType
import com.nostrvault.ui.screens.blossomShareLink
import com.nostrvault.ui.screens.dm.DMAttachment
import com.nostrvault.ui.screens.dm.DMMultiAttach
import com.nostrvault.ui.screens.dm.DMPastedImage
import com.nostrvault.ui.screens.dm.DMPickedItem
import com.nostrvault.ui.screens.dm.DMVideo
import com.nostrvault.ui.screens.dm.stripGifInPlace
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Sends a group message with several photos and videos (group chat fixes, plan §4): each picked one
 * is uploaded in the clear to your Blossom servers (a NIP-29 group is not end-to-end encrypted;
 * location dropped, a GIF keeps only its frames), a Vault item is already hosted and goes as its
 * link, and then ONE kind 9 goes out: the words, each link on its own line, and a NIP-92 `imeta`
 * per item. If any upload fails, nothing is sent and the tray keeps everything.
 * Apple twin: Views/Groups/GroupMediaSender.swift.
 */
internal object GroupMediaSender {
    /** What the tray holds: a photo or video from the phone, or one already in your Vault. */
    sealed interface Item {
        data class Picked(val uri: Uri) : Item
        data class Hosted(val item: BlossomMediaItem) : Item
    }

    /** One item ready to send: its public link (with an extension) and what the imeta says of it. */
    data class Uploaded(
        val url: String,
        val mime: String,
        val sha256: String? = null,
        val size: Long? = null,
        val width: Int? = null,
        val height: Int? = null,
    ) {
        /** NIP-92: what the link is, so other apps show it at its shape without fetching it first. */
        fun imeta(): List<String> = listOfNotNull(
            "imeta",
            "url $url",
            "m $mime",
            sha256?.let { "x $it" },
            size?.takeIf { it > 0 }?.let { "size $it" },
            if (width != null && height != null && width > 0 && height > 0) "dim ${width}x$height" else null,
        )
    }

    data class Outcome(
        /** Tray ids that couldn't be uploaded, with why. If any, nothing was sent. */
        val failed: Map<Long, String> = emptyMap(),
        /** Why the message didn't go (after every upload worked); null when it went. */
        val sendError: String? = null,
    ) {
        val sent get() = failed.isEmpty() && sendError == null
    }

    const val UPLOAD_FAILED = "Couldn't upload it. Check your media servers in Settings, then try again."
    const val DEVICE_ONLY =
        "That one is only on this device and couldn't be put on your media servers. Check them in Settings, then try again."

    /** The message's text: the words, then each link on its own line, in the order picked. */
    fun content(text: String, links: List<String>): String =
        (listOf(text.trim()) + links).filter { it.isNotEmpty() }.joinToString("\n")

    /**
     * Uploads every item in order ([upload] throws with the reason when one fails), then hands the
     * text and the imeta tags to [post], which returns why it didn't go. [post] is never called
     * when an upload failed.
     */
    suspend fun send(
        items: List<DMPickedItem<Item>>,
        text: String,
        upload: suspend (Item) -> Uploaded,
        onProgress: (String?) -> Unit = {},
        post: suspend (content: String, imetas: List<List<String>>) -> String?,
    ): Outcome {
        val done = mutableListOf<Uploaded>()
        val failed = linkedMapOf<Long, String>()
        for ((index, item) in items.withIndex()) {
            onProgress(DMMultiAttach.progress(index, items.size)?.replace("Sending", "Uploading"))
            try {
                done += upload(item.media)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failed[item.id] = e.message?.takeIf { it.isNotBlank() } ?: UPLOAD_FAILED
            }
        }
        onProgress(null)
        if (failed.isNotEmpty()) return Outcome(failed = failed)
        return Outcome(sendError = post(content(text, done.map { it.url }), done.map { it.imeta() }))
    }

    /** A pasted copy leaving the tray is deleted; a picked photo or a Vault item is the owner's and stays. */
    fun discard(item: Item) {
        if (item is Item.Picked) DMPastedImage.discard(item.uri)
    }

    /** The mime of a Vault item, whose server may only say "image" or "video". */
    fun hostedMime(item: BlossomMediaItem): String =
        blobMimeType(item.mimeType, item.localFile?.name ?: item.displayUrl)
            ?: when {
                item.isVideo -> "video/mp4"
                item.isGif -> "image/gif"
                else -> "image/jpeg"
            }

    fun isLoopback(url: String): Boolean {
        val host = runCatching { java.net.URI(url).host }.getOrNull()?.lowercase() ?: return false
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    /** A Vault item on a server others can reach: its link with an extension, no upload. */
    fun hosted(item: BlossomMediaItem): Uploaded =
        Uploaded(blossomShareLink(item), hostedMime(item), item.sha256.takeIf { it.length == 64 }, item.size)

    /** Uploads one item, or throws with a line for the tray. */
    suspend fun upload(context: Context, item: Item, blossom: BlossomService): Uploaded = when (item) {
        is Item.Hosted -> uploadHosted(context, item.item, blossom)
        is Item.Picked -> uploadPicked(context, item.uri, blossom)
    }

    /**
     * Nobody else can reach this device's relay, so a blob only here goes to your media servers first.
     * The Vault keeps originals, so it goes as a copy with the location removed (and a GIF's extra
     * blocks dropped), the same as a picked photo: never the original as it is.
     */
    private suspend fun uploadHosted(context: Context, item: BlossomMediaItem, blossom: BlossomService): Uploaded = withContext(Dispatchers.IO) {
        if (!isLoopback(item.displayUrl)) return@withContext hosted(item)
        val file = item.localFile?.takeIf { it.exists() } ?: throw IllegalStateException(DEVICE_ONLY)
        val mime = hostedMime(item)
        val temp = File.createTempFile("vault_upload_", ".tmp", context.cacheDir)
        try {
            file.inputStream().use { input -> temp.outputStream().use { input.copyTo(it) } }
            if (!cleanForUpload(temp, mime)) throw IllegalStateException(MediaPrivacy.FAILURE_MESSAGE)
            val sha256 = blossom.computeSHA256(temp)
            val size = temp.length()
            // The Vault already has the original: the stripped copy goes to the media servers only, not back into it (Tron #3369 L1).
            val url = blossom.uploadAndMirror(temp, sha256, mime, toHomeVault = false, saveLocally = false) ?: throw IllegalStateException(DEVICE_ONLY)
            Uploaded(DMAttachment.videoLink(url, extension(mime)), mime, sha256, size)
        } finally {
            temp.delete()
        }
    }

    /** Drops a GIF's extra blocks and any location from [file] in place. False: it must not be uploaded. */
    fun cleanForUpload(file: File, mime: String): Boolean {
        val video = DMVideo.isVideoMime(mime)
        return !(!video && stripGifInPlace(file) == false) && MediaPrivacy.removeLocation(file, mime)
    }

    private suspend fun uploadPicked(context: Context, uri: Uri, blossom: BlossomService): Uploaded = withContext(Dispatchers.IO) {
        val temp = File.createTempFile("group_upload_", ".tmp", context.cacheDir)
        try {
            val input = context.contentResolver.openInputStream(uri) ?: throw IllegalStateException("Couldn't read it.")
            temp.outputStream().use { out -> input.use { it.copyTo(out) } }
            val mime = context.contentResolver.getType(uri) ?: DMPastedImage.mimeType(uri) ?: "image/jpeg"
            val video = DMVideo.isVideoMime(mime)
            if (!video && !mime.startsWith("image/")) throw IllegalStateException("Only photos and videos go in a message.")
            if (!cleanForUpload(temp, mime)) throw IllegalStateException(MediaPrivacy.FAILURE_MESSAGE)
            val sha256 = blossom.computeSHA256(temp)
            val size = temp.length()
            val dim = if (video) videoSize(temp) else photoSize(temp)
            val url = blossom.uploadAndMirror(temp, sha256, mime, toHomeVault = false) ?: throw IllegalStateException(UPLOAD_FAILED)
            // The bubble and other apps tell a photo or video by its extension, so the link always has one.
            Uploaded(DMAttachment.videoLink(url, extension(mime)), mime, sha256, size, dim?.first, dim?.second)
        } finally {
            temp.delete()
        }
    }

    fun extension(mime: String): String =
        if (DMVideo.isVideoMime(mime)) DMVideo.extension(mime) else GroupPhotoUpload.extension(mime)

    /** [w] x [h] as shown: turned on its side when [degrees] is a quarter turn. */
    fun turned(w: Int, h: Int, degrees: Int): Pair<Int, Int>? = when {
        w <= 0 || h <= 0 -> null
        degrees % 180 != 0 -> h to w
        else -> w to h
    }

    private fun photoSize(file: File): Pair<Int, Int>? = runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        turned(bounds.outWidth, bounds.outHeight, ExifInterface(file).rotationDegrees)
    }.getOrNull()

    private fun videoSize(file: File): Pair<Int, Int>? = runCatching {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(file.path)
            fun n(key: Int) = r.extractMetadata(key)?.toIntOrNull() ?: 0
            turned(
                n(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH), n(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT),
                n(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION),
            )
        } finally {
            r.release()
        }
    }.getOrNull()
}
