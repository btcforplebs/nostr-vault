package com.nostrvault.service

import okhttp3.Interceptor
import okhttp3.Response
import okhttp3.ResponseBody.Companion.asResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer
import java.io.IOException

/**
 * Low data's 5 MB read cap for photos (docs/media-engine-rules.md): an image
 * request carrying [HEADER] stops reading at that many bytes and fails with
 * [PhotoOverCap], which the tile turns into a tap box. A Content-Length over
 * the cap fails before any of the body is read; a body of unknown length
 * fails once it passes the cap. The header never leaves the phone.
 */
object PhotoReadCap : Interceptor {
    const val HEADER = "X-NV-Read-Cap"

    /** The photo is bigger than Low data reads without a tap; [bytes] when the server said. */
    class PhotoOverCap(val bytes: Long?) : IOException("photo over the Low data cap")

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val cap = request.header(HEADER)?.toLongOrNull()
            ?: return chain.proceed(request)
        val response = chain.proceed(request.newBuilder().removeHeader(HEADER).build())
        if (cap <= 0 || !response.isSuccessful) return response
        val body = response.body ?: return response
        val length = body.contentLength()
        if (length > cap) {
            response.close()
            throw PhotoOverCap(length)
        }
        if (length >= 0) return response
        val capped = object : ForwardingSource(body.source()) {
            var read = 0L
            override fun read(sink: Buffer, byteCount: Long): Long {
                val n = super.read(sink, byteCount)
                if (n > 0) {
                    read += n
                    if (read > cap) throw PhotoOverCap(null)
                }
                return n
            }
        }
        return response.newBuilder().body(capped.buffer().asResponseBody(body.contentType(), -1)).build()
    }
}
