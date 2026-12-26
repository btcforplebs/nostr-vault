package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.BlossomService.Companion.TAG
import kotlinx.coroutines.delay
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * After a server says it stored a file, ask it for the file. nostr.media answered 200 with a proper blob descriptor
 * and kept nothing, so posts went out with a dead link (2026-12-25). Only a steady "not here" (404 or 410) fails the
 * upload; no answer, a refusal or a server error proves nothing and leaves it as it was.
 */
object UploadLoadsCheck {
    /** Pauses before each further ask after a "not here": about 5 s in all, for a server that is slow to serve a new file. */
    internal val RETRY_DELAYS_MS = listOf(1_000L, 1_500L, 2_500L)

    /** The longest one ask may take; past it the answer is unknown. */
    private const val ASK_TIMEOUT_MS = 5_000L

    /** Servers whose last checked upload wasn't there, spelled as in the mirror list. In memory only. */
    private val losing: MutableSet<String> = ConcurrentHashMap.newKeySet()

    /** Whether [server] lost the last file checked there: a link guessed under it would likely be dead too. */
    fun lostLast(server: String): Boolean = server.trimEnd('/') in losing

    internal fun saysMissing(code: Int): Boolean = code == 404 || code == 410

    /**
     * False only when [server] says every time that [url], the link it just gave, isn't there.
     *
     * A GET for one byte, not a HEAD: a Nostr Vault answers HEAD with 404 for a file no public note names yet, which
     * is every file here. Only the headers are read. Each ask carries a new
     * query: a CDN may keep a 404 for hours, so asking for the plain link early could break it for readers of a slow
     * but honest server. Only the last ask is the plain link, for a server that refuses unknown queries.
     */
    internal suspend fun loads(
        client: OkHttpClient,
        url: String,
        server: String,
        delaysMs: List<Long> = RETRY_DELAYS_MS,
    ): Boolean {
        // A home-network or .fips link never goes in a post, and may only open for the owner's own devices.
        if (com.nostrvault.relay.isPrivateNetworkURL(url)) return true
        val link = url.toHttpUrlOrNull() ?: return true
        // The same connections and route as the upload, with a short limit.
        val asker = client.newBuilder().callTimeout(ASK_TIMEOUT_MS, TimeUnit.MILLISECONDS).build()
        for (attempt in 0..delaysMs.size + 1) {
            delaysMs.getOrNull(attempt - 1)?.let { delay(it) }
            val target = if (attempt > delaysMs.size) link else link.newBuilder().addQueryParameter("check", UUID.randomUUID().toString()).build()
            val code = try {
                asker.newCall(Request.Builder().url(target).header("Range", "bytes=0-0").build()).execute().use { it.code }
            } catch (e: java.io.IOException) {
                Log.i(TAG, "Couldn't check the upload on $server (${e.message}); taking its word")
                return true
            }
            if (!saysMissing(code)) {
                if (code in 200..299) losing -= server.trimEnd('/')
                return true
            }
        }
        losing += server.trimEnd('/')
        return false
    }
}
