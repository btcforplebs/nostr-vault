package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.BlossomService.Companion.TAG
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** What a BUD-04 `PUT /mirror` got. Apple twin `BlossomService.MirrorReply`. */
sealed class MirrorReply {
    data class Hosted(val url: String) : MirrorReply()
    /** The server doesn't do BUD-04: upload the file instead. */
    data object Unsupported : MirrorReply()
    data class Refused(val status: Int) : MirrorReply()
    data object Failed : MirrorReply()

    companion object {
        /** How an HTTP answer to `/mirror` reads, before the body is looked at. */
        fun forStatus(status: Int): MirrorReply? = when {
            status == 200 || status == 201 -> null
            status == 404 || status == 405 || status == 501 -> Unsupported
            else -> Refused(status)
        }
    }
}

/**
 * BUD-04 `PUT /mirror` `{url}`: asks [server] to fetch a blob another server already has, so a big file goes up from
 * this phone once. [authHeader]: the same 24242 upload authorisation (`x` = hash) the upload used. F4 design §1a.
 */
suspend fun BlossomService.mirrorRequest(server: String, from: String, sha256: String, authHeader: String): MirrorReply =
    withContext(Dispatchers.IO) {
        if (!server.lowercase().startsWith("https://")) return@withContext MirrorReply.Failed
        val body = buildJsonObject { put("url", from) }.toString().toRequestBody("application/json".toMediaType())
        val request = Request.Builder()
            .url("${server.trimEnd('/')}/mirror")
            .put(body)
            .addHeader("Authorization", "Nostr $authHeader")
            .build()
        try {
            remoteClient.newCall(request).execute().use { response ->
                MirrorReply.forStatus(response.code)?.let { reply ->
                    if (reply is MirrorReply.Refused) BlossomRefusals.record(sha256, server, response.code, response.header("X-Reason"))
                    return@withContext reply
                }
                val url = BlossomUploadReply.hostedUrl(response.body?.string(), server, sha256, onDeviceRelay = false)
                when {
                    url == null -> MirrorReply.Failed
                    // "Stored" isn't enough: a copy that isn't there must not go in the post.
                    UploadLoadsCheck.loads(remoteClient, url, server) -> MirrorReply.Hosted(url)
                    else -> {
                        Log.w(TAG, "$server said it mirrored ${sha256.take(8)}, but the file isn't there")
                        MirrorReply.Failed
                    }
                }
            }
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            Log.w(TAG, "mirror to $server failed: ${e.message}")
            MirrorReply.Failed
        }
    }
