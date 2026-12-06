package com.nostrvault.service.audio

import android.media.MediaMetadataRetriever
import com.nostrvault.service.BlossomService
import com.nostrvault.service.BlossomService.UploadSource
import com.nostrvault.service.MirrorReply
import com.nostrvault.service.createAuthHeader
import com.nostrvault.service.mirrorRequest
import com.nostrvault.service.saveToLocalRelay
import com.nostrvault.service.uploadToServer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import java.io.File
import java.security.MessageDigest

/**
 * "Publish audio", shared by episodes and songs (F4 design §1a):
 * 1. hash the file on the phone, read its type and duration;
 * 2. keep a copy on this phone's Vault (skipped over 256 MB);
 * 3. upload once to the first public server in the owner's list that takes it (BUD-06 preflight in [uploadToServer]);
 * 4. ask every other server to `PUT /mirror` it (BUD-04), falling back to `PUT /upload` from the file.
 *
 * One 24242 authorisation, signed by the **owner** (servers bill and whitelist by owner; Blossom URLs are
 * content-addressed, so a show-signed episode can point at them). Rows update as each server answers; the event may
 * go out once one public server has the file ([AudioPublishPlan.canPublish]). One instance per publish screen.
 * Apple twin `AudioPublishService.swift`.
 */
class AudioPublishService(private val blossom: BlossomService) {
    private val _rows = MutableStateFlow<Map<String, AudioPublishPlan.Status>>(emptyMap())
    val rows: StateFlow<Map<String, AudioPublishPlan.Status>> = _rows.asStateFlow()
    private val _order = MutableStateFlow<List<String>>(emptyList())
    val order: StateFlow<List<String>> = _order.asStateFlow()
    private val _vaultNote = MutableStateFlow<String?>(null)
    val vaultNote: StateFlow<String?> = _vaultNote.asStateFlow()

    class PublishError(message: String) : Exception(message)

    private fun set(server: String, status: AudioPublishPlan.Status) = _rows.update { it + (server to status) }

    /** Sends [file] everywhere and returns where it is. Throws [PublishError] only when no public server has it. */
    suspend fun publish(file: File, mime: String, servers: List<String>): PublishedAudio {
        val (sha, size) = hash(file) ?: throw PublishError("Couldn't read the file.")
        val duration = duration(file)
        val targets = AudioPublishPlan.publicServers(servers)
        if (targets.isEmpty()) throw PublishError("Add a public media server first (Settings › Media Servers).")
        _order.value = targets
        _rows.value = targets.associateWith { AudioPublishPlan.Status.Waiting }
        val auth = runCatching { blossom.createAuthHeader("upload", sha) }.getOrNull()
            ?: throw PublishError("Couldn't sign the upload with this account.")

        _vaultNote.value = AudioPublishPlan.vaultSkip(size)
        // saveToLocalRelay blocks on its HTTP call, and callers run this from the UI's scope.
        val vaultMissed = _vaultNote.value == null &&
            !withContext(Dispatchers.IO) { blossom.saveToLocalRelay(file, sha, mime, auth) }
        if (vaultMissed) _vaultNote.value = AudioPublishPlan.VAULT_MISSED

        // Upload once, to the first server that will take it.
        var first: String? = null
        for (server in targets) {
            if (first != null) break
            set(server, AudioPublishPlan.Status.Sending)
            val url = runCatching {
                blossom.uploadToServer(UploadSource.FileSource(file), server, sha, mime, auth)
            }.getOrNull()
            if (url != null) {
                set(server, AudioPublishPlan.Status.Done(url))
                first = url
            } else {
                set(server, AudioPublishPlan.Status.Failed("Didn't take it"))
            }
        }
        val source = first ?: throw PublishError("No public server took the file.")
        if (vaultMissed) _vaultNote.value = AudioPublishPlan.VAULT_MISSED_PUBLIC_HAS_IT

        // Everyone else fetches it from there; the file goes up again only where mirroring isn't offered.
        coroutineScope {
            targets.filter { _rows.value[it] == AudioPublishPlan.Status.Waiting }.map { server ->
                set(server, AudioPublishPlan.Status.Sending)
                async {
                    val status = when (val reply = blossom.mirrorRequest(server, source, sha, auth)) {
                        is MirrorReply.Hosted -> AudioPublishPlan.Status.Done(reply.url)
                        is MirrorReply.Refused -> AudioPublishPlan.Status.Failed("Refused (${reply.status})")
                        MirrorReply.Unsupported, MirrorReply.Failed ->
                            runCatching { blossom.uploadToServer(UploadSource.FileSource(file), server, sha, mime, auth) }
                                .getOrNull()?.let { AudioPublishPlan.Status.Done(it) }
                                ?: AudioPublishPlan.Status.Failed("Didn't take it")
                    }
                    set(server, status)
                }
            }.awaitAll()
        }

        return PublishedAudio(AudioPublishPlan.hostedUrls(targets, _rows.value), mime, sha, size, duration)
    }

    companion object {
        /** sha256 and size, streamed so a long episode isn't read into memory. */
        suspend fun hash(file: File): Pair<String, Long>? = withContext(Dispatchers.IO) {
            runCatching {
                val digest = MessageDigest.getInstance("SHA-256")
                var size = 0L
                file.inputStream().use { input ->
                    val buf = ByteArray(1 shl 20)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        digest.update(buf, 0, n)
                        size += n
                    }
                }
                if (size == 0L) null else digest.digest().joinToString("") { "%02x".format(it) } to size
            }.getOrNull()
        }

        /** Whole seconds, or null when the platform can't tell. */
        suspend fun duration(file: File): Int? = withContext(Dispatchers.IO) {
            val r = MediaMetadataRetriever()
            try {
                r.setDataSource(file.absolutePath)
                r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
                    ?.takeIf { it > 0 }?.let { ((it + 500) / 1000).toInt() }
            } catch (_: Exception) {
                null
            } finally {
                runCatching { r.release() }
            }
        }
    }
}
