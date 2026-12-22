package com.nostrvault.service

import okhttp3.Interceptor
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.asResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.IOException
import okio.buffer

/**
 * A per-request download cap for the shared image client ([ImageHttp.images]):
 * a request carrying [HEADER] (a byte count) fails when the file is bigger,
 * whether the size is announced or only found while reading. The header never
 * leaves the phone. Custom emoji ask for 2 MB (iOS #3847): a note can tag
 * hundreds, each a download.
 */
object ImageByteCap : Interceptor {
    const val HEADER = "X-NV-Max-Bytes"

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val max = request.header(HEADER)?.toLongOrNull() ?: return chain.proceed(request)
        val response = chain.proceed(request.newBuilder().removeHeader(HEADER).build())
        val body = response.body ?: return response
        if (body.contentLength() > max) {
            body.close()
            return response.newBuilder()
                .code(413).message("Over $max bytes")
                .body("".toResponseBody(null))
                .build()
        }
        return response.newBuilder().body(capped(body, max)).build()
    }

    /** [body], failing once more than [max] bytes are read. */
    private fun capped(body: ResponseBody, max: Long): ResponseBody {
        val source = object : ForwardingSource(body.source()) {
            var total = 0L
            override fun read(sink: Buffer, byteCount: Long): Long {
                val n = super.read(sink, byteCount)
                if (n > 0) {
                    total += n
                    if (total > max) throw IOException("Image over $max bytes")
                }
                return n
            }
        }
        return source.buffer().asResponseBody(body.contentType(), body.contentLength())
    }
}
