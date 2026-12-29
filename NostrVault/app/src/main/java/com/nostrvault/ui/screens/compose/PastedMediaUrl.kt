package com.nostrvault.ui.screens.compose

import com.nostrvault.service.MediaSaveService
import com.nostrvault.fips.FipsHostGuard
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException

/**
 * Downloads a media link pasted into the composer. A `.fips` address is refused before anything is dialed, in the
 * link and in every redirect: this path has no way onto the mesh, and looking the name up would tell a resolver
 * the npub ([FipsHostGuard]).
 */
internal object PastedMediaUrl {
    private const val MAX_REDIRECTS = 10

    class MeshAddress : IOException("a .fips address opens in the browser, not here")

    /** Post waits for the download, so it can't go on for good. */
    private val defaultClient: OkHttpClient by lazy { OkHttpClient.Builder().callTimeout(2, java.util.concurrent.TimeUnit.MINUTES).build() }

    /** More than any media server here takes. */
    private const val MAX_BYTES = 512L * 1024 * 1024

    /**
     * Saves [url] to [into]; its content type. Throws on a `.fips` host, an error status, a network failure,
     * something that is no photo or video, or a file over [maxBytes].
     */
    fun download(url: String, into: File, client: OkHttpClient = defaultClient, maxBytes: Long = MAX_BYTES): String {
        // Each hop is checked here, so OkHttp must not follow one by itself.
        val oneHop = client.newBuilder().followRedirects(false).followSslRedirects(false).build()
        var next = url.toHttpUrl()
        repeat(MAX_REDIRECTS + 1) {
            if (FipsHostGuard.isFipsHost(next.host)) throw MeshAddress()
            oneHop.newCall(Request.Builder().url(next).build()).execute().use { response ->
                if (response.isRedirect) {
                    val target = response.header("Location")?.let(next::resolve) ?: throw IOException("bad redirect")
                    if (next.isHttps && !target.isHttps) throw IOException("redirected to an unencrypted address")
                    next = target
                    return@repeat
                }
                if (!response.isSuccessful) throw IOException("HTTP ${response.code}")
                val body = response.body ?: throw IOException("empty answer")
                val said = response.header("Content-Type")?.substringBefore(';')?.trim()?.lowercase()?.ifEmpty { null }
                // Media servers often don't name the type; then the link's own ending says it.
                val type = if (said == null || said == "application/octet-stream") MediaSaveService.mimeTypeForExtension(url) else said
                if (type == null || !(type.startsWith("image/") || type.startsWith("video/"))) throw IOException("that link isn't a photo or video")
                into.outputStream().use { out ->
                    val input = body.byteStream()
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        total += n
                        if (total > maxBytes) throw IOException("the file is too big")
                        out.write(buffer, 0, n)
                    }
                }
                return type
            }
        }
        throw IOException("too many redirects")
    }
}
