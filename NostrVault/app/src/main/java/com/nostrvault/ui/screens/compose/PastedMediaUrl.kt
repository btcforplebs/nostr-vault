package com.nostrvault.ui.screens.compose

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

    private val defaultClient: OkHttpClient by lazy { OkHttpClient() }

    /** Saves [url] to [into]; its content type. Throws on a `.fips` host, an error status or a network failure. */
    fun download(url: String, into: File, client: OkHttpClient = defaultClient): String {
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
                into.outputStream().use { body.byteStream().copyTo(it) }
                return response.header("Content-Type") ?: "application/octet-stream"
            }
        }
        throw IOException("too many redirects")
    }
}
