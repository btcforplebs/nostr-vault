package com.nostrvault.ui.screens

import com.nostrvault.ui.screens.groups.GroupMediaSender
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.BlobDescriptor
import com.nostrvault.service.BlossomService
import com.nostrvault.service.FileType
import com.nostrvault.service.NostrService
import com.nostrvault.service.StatsService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/**
 * What the relay's Blossom media picker lists. Shared by the post composer
 * and the live stream chat (iOS `ComposeView.relayBlossomMedia`, #307).
 */
@Singleton
class BlossomPickerMedia @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val blossomService: BlossomService,
    private val statsService: StatsService,
) {
    /**
     * The owner's media for the relay picker, newest first. Each item's
     * `displayUrl` is on a server that lists the file, an outside one first, so
     * the link works for readers. A file no outside server lists keeps a link
     * only you can open ([GroupMediaSender.onlyYouCanOpen]) and is uploaded when
     * it is sent. `localFile` is set when the blob is also on this device.
     * Throws [ServersUnreachable] when there is nothing to show because servers didn't answer.
     */
    suspend fun load(): List<BlossomMediaItem> = withContext(Dispatchers.IO) {
        var unanswered = false
        try {
            val config = configStore.config.value
            val pubkey = nostrService.ownerHexPubkey
            val localBase = blossomService.localBlossomURL()

            // Dedupe across local files, the local relay, and external mirrors by sha256.
            val items = linkedMapOf<String, BlossomMediaItem>()

            fun isHash(s: String) = s.length == 64 && s.all { it in "0123456789abcdef" }

            // This device's copy opens only here; an outside server that lists the file replaces it below.
            fun localUrl(sha256: String, fallbackUrl: String?): String? = fallbackUrl ?: localBase?.let { "$it/$sha256" }

            // 1. Files cached in the local relay's blossom directory.
            val blossomDir = config.relayDataDir?.let { File(it, config.blossomPath) }
            if (blossomDir != null && blossomDir.exists()) {
                blossomDir.listFiles()?.forEach { file ->
                    if (!file.isFile) return@forEach
                    val sha = file.nameWithoutExtension
                    if (!isHash(sha)) return@forEach
                    val kind = blobMimeType(null, file.name) ?: when (statsService.detectFileType(file)) {
                        FileType.IMAGE -> "image"
                        FileType.VIDEO -> "video"
                        else -> return@forEach
                    }
                    val url = localUrl(sha, localBase?.let { "$it/${file.name}" }) ?: return@forEach
                    items[sha] = BlossomMediaItem(
                        sha256 = sha,
                        displayUrl = url,
                        localFile = file,
                        mimeType = kind,
                        size = file.length(),
                        uploaded = null,
                        lastModified = file.lastModified(),
                        isLocal = true,
                    )
                }
            }

            // 2. The local relay + external mirrors via the Blossom /list/<pubkey> endpoint,
            //    so media that lives only on a mirror still appears in the picker.
            if (pubkey.isNotEmpty()) {
                val sources = buildList {
                    add(null) // local relay (default nostrURL base)
                    addAll(config.activeBlossomMirrors)
                }
                val blobLists = coroutineScope {
                    sources.map { base ->
                        async {
                            val list = try {
                                if (base == null) statsService.blobListOrNull(pubkey, config.localBlossomBaseURL)
                                else statsService.blobListOrNull(pubkey, base)
                            } catch (e: Exception) {
                                null
                            }
                            if (list == null) unanswered = true
                            base to list.orEmpty()
                        }
                    }.awaitAll()
                }
                val holders = holders(blobLists)
                blobLists.flatMap { it.second }.forEach { blob ->
                    val sha = blob.sha256?.lowercase() ?: return@forEach
                    if (!isHash(sha)) return@forEach
                    val held = pickerLink(sha, holders[sha].orEmpty())
                    val existing = items[sha]
                    if (existing != null) {
                        // A server knows the real type and upload time; the local file doesn't.
                        items[sha] = existing.copy(
                            displayUrl = held ?: existing.displayUrl,
                            mimeType = blob.type?.takeIf { '/' in it } ?: existing.mimeType,
                            uploaded = oldestUploaded(existing.uploaded, blob.uploaded),
                        )
                        return@forEach
                    }
                    val url = held ?: localUrl(sha, blob.url) ?: return@forEach
                    items[sha] = BlossomMediaItem(
                        sha256 = sha,
                        displayUrl = url,
                        localFile = null,
                        mimeType = blob.type ?: blobMimeType(null, blob.url),
                        size = blob.size,
                        uploaded = blob.uploaded,
                        lastModified = null,
                        isLocal = false,
                    )
                }
            }

            // Photos, videos and audio, as iOS relayBlossomMedia lists them.
            items.values
                .filter { it.isImage || it.isVideo || it.isAudio }
                .sortedByDescending { it.sortTime }
                .also { if (it.isEmpty() && unanswered) throw ServersUnreachable() }
        } catch (e: ServersUnreachable) {
            throw e
        } catch (e: Exception) {
            Log.e("BlossomPickerMedia", "Failed to load blossom media items", e)
            emptyList()
        }
    }
}

/**
 * The upload date to keep when two servers list the same blob: the oldest,
 * so the order the servers answer in never changes a file's date.
 */
internal fun oldestUploaded(a: Long?, b: Long?): Long? = listOfNotNull(a, b).minOrNull()

/** Nothing to pick from, and at least one server didn't answer: not the same as having no media. */
class ServersUnreachable : Exception("Couldn't reach your media servers. Check your connection and try again.")

/** Which servers list each file, in the order they are set up; this device's relay (null) is no holder. */
internal fun holders(lists: List<Pair<String?, List<BlobDescriptor>>>): Map<String, List<String>> {
    val out = mutableMapOf<String, MutableList<String>>()
    for ((base, blobs) in lists) if (base != null) for (blob in blobs) {
        blob.sha256?.lowercase()?.let { out.getOrPut(it) { mutableListOf() } += base }
    }
    return out
}

/** The file's link on a server that has it: one everyone can open first, else the first; null when none has it. */
internal fun pickerLink(sha256: String, holders: List<String>): String? =
    (holders.firstOrNull { !GroupMediaSender.onlyYouCanOpen(it) } ?: holders.firstOrNull())
        ?.let { "${it.trimEnd('/')}/$sha256" }

/**
 * The link to send for a picked file. A mirror URL is the bare
 * `{server}/{sha256}`, and with no extension a chat or DM shows it as text,
 * not a picture; Blossom servers serve the same blob at `/{sha256}.{ext}`
 * (BUD-01), so the extension is added from the file's type.
 */
internal fun blossomShareLink(item: BlossomMediaItem): String {
    val url = item.displayUrl
    val path = url.substringBefore('?').substringBefore('#').substringAfterLast('/')
    if ('.' in path) return url
    val mime = blobMimeType(item.mimeType, item.localFile?.name)
        ?: when {
            item.isVideo -> "video/mp4"
            item.isAudio -> "audio/mpeg"
            else -> "image/jpeg"
        }
    val ext = com.nostrvault.service.MediaSaveService.extensionForMimeType(mime)
    val cut = url.indexOfFirst { it == '?' || it == '#' }.let { if (it < 0) url.length else it }
    return url.substring(0, cut) + "." + ext + url.substring(cut)
}
