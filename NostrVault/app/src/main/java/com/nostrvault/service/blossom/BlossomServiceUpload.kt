package com.nostrvault.service

import android.util.Log
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import okhttp3.*
import com.nostrvault.data.model.MediaPostRetry
import com.nostrvault.data.model.ServerRefusal
import com.nostrvault.service.BlossomService.Companion.TAG
import com.nostrvault.service.BlossomService.PostUploadOutcome
import com.nostrvault.service.BlossomService.UploadAttempt
import com.nostrvault.service.BlossomService.UploadSource

    internal suspend fun BlossomService.upload(
        source: UploadSource,
        sha256: String,
        contentType: String,
        skipOutsideServers: Boolean,
        /** False for DM attachments: the vault's mesh door serves any blob to anyone with its hash. */
        toHomeVault: Boolean = true,
        /** The account a note's media is signed as; null signs as the owner (see signAuthHeader). */
        signAs: com.nostrvault.data.model.PostingAccount.Lock? = null,
        /** False: outside servers only, no copy on this phone's relay (a derived copy of a blob the Vault already has). */
        saveLocally: Boolean = true,
        /** Servers that refused or lost this file a moment ago: not sent it again. */
        justRefused: List<ServerRefusal> = emptyList(),
    ): UploadAttempt {
        // Read now: the caller may delete its temp file once this returns.
        val size = when (source) {
            is UploadSource.Data -> source.data.size.toLong()
            is UploadSource.FileSource -> source.file.length()
        }
        val attempt = uploadOnce(source, sha256, contentType, skipOutsideServers, toHomeVault, signAs, saveLocally, justRefused)
        // The owner's media only, and never a DM attachment (the vault serves any blob to anyone with its hash).
        val asOwner = signAs == null || signAs.hex.equals(nostrService.ownerHexPubkey, ignoreCase = true)
        if (toHomeVault && asOwner) fileNoteServers(attempt, configStore.config.value.activeBlossomMirrors)?.let { servers ->
            homeVault.offerFileNote(sha256, contentType, size, servers)
        }
        return attempt
    }

    private suspend fun BlossomService.uploadOnce(
        source: UploadSource,
        sha256: String,
        contentType: String,
        skipOutsideServers: Boolean,
        toHomeVault: Boolean,
        signAs: com.nostrvault.data.model.PostingAccount.Lock?,
        saveLocally: Boolean,
        justRefused: List<ServerRefusal>,
    ): UploadAttempt = withContext(Dispatchers.IO) {
        // Sign the BUD-02 auth event ONCE and reuse it for the local relay and
        // every mirror. The event is server-agnostic (no "u" tag), so one
        // signature is valid everywhere. This is required for external signers:
        // Amber serializes signing through a single activity and fails on the
        // concurrent requests that per-destination signing would produce.
        val authHeader = createAuthHeader("upload", sha256, signAs = signAs)
        // The owner's own server never hosts a note another account posts.
        val asOwner = signAs == null || signAs.hex.equals(nostrService.ownerHexPubkey, ignoreCase = true)
        if (authHeader.isEmpty()) {
            Log.e(TAG, "Upload aborted: could not create Blossom auth event (signer unavailable)")
            return@withContext UploadAttempt(PostUploadOutcome.NotSavedOnDevice, null)
        }

        val localUrl = if (saveLocally) localBlossomURL() else null
        val localOk = when {
            localUrl == null -> false
            source is UploadSource.Data -> saveToLocalRelay(source.data, sha256, contentType, authHeader)
            else -> saveToLocalRelay((source as UploadSource.FileSource).file, sha256, contentType, authHeader)
        }
        if (!localOk) Log.w(TAG, "Local relay upload failed for ${sha256.take(8)} — continuing with mirrors")
        // The owner's home vault on the mesh gets a copy too; it queues while unreachable.
        if (toHomeVault) when (source) {
            is UploadSource.Data -> homeVault.offerBlob(sha256, contentType, source.data)
            is UploadSource.FileSource -> homeVault.offerBlob(sha256, contentType, source.file)
        }
        val savedLocalUrl = if (localOk && localUrl != null) "$localUrl/$sha256" else null

        fun notHosted(mirrors: List<String>): PostUploadOutcome = notHostedOutcome(localOk, mirrors)

        val mirrors = configStore.config.value.activeBlossomMirrors

        // An external Blossom server on a public address (Nostr Vault for Mac
        // on a domain) already hosts it: its URL is the one the post carries.
        // Mirrors still get a copy, but one pass and no wait. A LAN or
        // Tailscale address only opens for the owner, so it takes the normal
        // path below, like the built-in relay.
        // The owner's server, so not for a note another account posts: that goes through the mirrors.
        if (savedLocalUrl != null && !com.nostrvault.relay.isPrivateNetworkURL(savedLocalUrl) && asOwner) {
            if (mirrors.isNotEmpty() && !skipOutsideServers) {
                scope.launch { mirrorUploadPass(source, mirrors, sha256, contentType, authHeader) }
            }
            return@withContext UploadAttempt(PostUploadOutcome.Hosted(savedLocalUrl), savedLocalUrl)
        }

        if (mirrors.isEmpty()) {
            Log.e(TAG, "No Blossom mirrors configured — refusing to embed a localhost media URL")
            return@withContext UploadAttempt(notHosted(mirrors), savedLocalUrl)
        }

        // Only skip when the blob is safe here; if the local save failed, an
        // outside server is the only place it can go, so try them anyway.
        if (skipOutsideServers && localOk) {
            Log.i(TAG, "Saved ${sha256.take(8)} on this device only — an earlier attachment found every outside server down")
            return@withContext UploadAttempt(PostUploadOutcome.SavedOnDevice(mirrors), savedLocalUrl)
        }

        BlossomRefusals.clear(sha256)
        fun notRefused(refusals: List<ServerRefusal>) = mirrors.filterNot { mirror ->
            refusals.any { it.server == mirror && MediaPostRetry.isPermanentRefusal(it.status) }
        }
        var external = mirrorUploadPass(source, notRefused(justRefused), sha256, contentType, authHeader)
        var refusals = justRefused + BlossomRefusals.take(sha256)

        // Only home-network servers: they have their copy, and no other try gives a link others can open.
        val outside = mirrors.filterNot { com.nostrvault.relay.isPrivateNetworkURL(it) }
        if (external == null && outside.isEmpty()) return@withContext UploadAttempt(notHosted(outside), savedLocalUrl)

        // A sleeping mirror host (e.g. the Mac relay over LAN/Tailscale) is often
        // woken *by* the first pass's connection attempts (wake-on-network) but
        // isn't up fast enough to serve it. Wait and retry the whole pass once
        // before handing the post to the queue. A server that refused or lost
        // the file is awake and would do the same again, so it is left out.
        val again = notRefused(refusals)
        if (external == null && again.any { it in outside }) {
            Log.w(TAG, "All Blossom mirrors failed — retrying once in 10s in case a sleeping host is still waking")
            delay(10_000)
            external = mirrorUploadPass(source, again, sha256, contentType, authHeader)
            val later = BlossomRefusals.take(sha256)
            refusals = refusals.filterNot { old -> later.any { it.server == old.server } } + later
        }

        if (external == null) {
            Log.e(TAG, "All Blossom mirror uploads failed for ${sha256.take(8)} (saved on this device: $localOk)")
            return@withContext UploadAttempt(notHostedOutcome(localOk, outside, refusals), savedLocalUrl)
        }
        UploadAttempt(PostUploadOutcome.Hosted(external), savedLocalUrl)
    }

/**
 * The servers a file note names for one upload (RESEARCH/NV_MEDIA_LIVE_FILE_NOTES_PLAN.md gap 1), or null for no note.
 * Hosted: the server that took it first, then the other mirrors the pass sent it to (the other devices' tile check
 * drops a dead one). Kept on this device only: none, since the home vault gets the blob from the same queue. Never
 * saved anywhere: no note.
 */
internal fun fileNoteServers(attempt: BlossomService.UploadAttempt, mirrors: List<String>): List<String>? =
    when (val outcome = attempt.outcome) {
        is BlossomService.PostUploadOutcome.Hosted -> {
            val first = mirrors.firstOrNull { outcome.url.startsWith(it.trimEnd('/') + "/") }
                ?: com.nostrvault.relay.blossomOrigin(outcome.url)
            (listOfNotNull(first) + mirrors).map { it.trimEnd('/') }.distinct()
        }
        BlossomService.PostUploadOutcome.NotSavedOnDevice -> null
        else -> emptyList()
    }

/**
 * What to report when no outside server hosted a blob. A post may only wait for a server if the blob is actually on
 * this device. With no media server at all it is [BlossomService.PostUploadOutcome.NoOutsideServer], the "set up a
 * media server" path, as on iPhone: never a post that waits on the home vault alone, since a mesh-only note is one
 * no other app can load (NIP-F1).
 */
internal fun notHostedOutcome(
    localOk: Boolean,
    mirrors: List<String>,
    refusals: List<ServerRefusal> = emptyList(),
): BlossomService.PostUploadOutcome = when {
    !localOk -> BlossomService.PostUploadOutcome.NotSavedOnDevice
    mirrors.isEmpty() -> BlossomService.PostUploadOutcome.NoOutsideServer
    else -> BlossomService.PostUploadOutcome.SavedOnDevice(mirrors, refusals)
}
