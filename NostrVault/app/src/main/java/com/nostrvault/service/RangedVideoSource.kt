package com.nostrvault.service

import android.media.MediaDataSource
import com.nostrvault.fips.FipsHostGuard
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * A remote video for [android.media.MediaMetadataRetriever], read by HTTP byte
 * range with a byte budget (NV 3.5 media engine: a video's still is read by
 * byte range).
 *
 * Given the URL, the retriever's own HTTP stack reads ahead in big
 * sequential chunks. The Android BEFORE bench measured 0.5 to 5.8 MB per
 * still on ordinary phone MP4s, whose `moov` sits at the end. This source
 * asks only for the blocks the retriever touches (the header, the `moov` at
 * the end, the first key frame). Past [budget] bytes it fails instead of
 * reading the rest of the clip.
 *
 * A server that ignores Range (it sends the whole file with a 200) is
 * refused: reading that answer would be the whole clip.
 */
class RangedVideoSource(val reader: RangedVideoReader) : MediaDataSource() {
    override fun getSize(): Long = reader.size()
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int =
        reader.readAt(position, buffer, offset, size)
    override fun close() = reader.close()

    companion object {
        private val client: OkHttpClient by lazy {
            ImageHttp.root.newBuilder()
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(10, TimeUnit.SECONDS)
                .addInterceptor(FipsHostGuard)
                .build()
        }

        /** Reads [url] by Range over the app's shared pool. */
        fun forUrl(url: String, active: () -> Boolean): RangedVideoSource =
            RangedVideoSource(RangedVideoReader({ start, end -> httpRange(url, start, end) }, active = active))

        private fun httpRange(url: String, start: Long, endInclusive: Long): RangedVideoReader.RangeAnswer {
            val request = Request.Builder().url(url).header("Range", "bytes=$start-$endInclusive").build()
            client.newCall(request).execute().use { response ->
                if (response.code != 206) throw IOException("HTTP ${response.code} for a range")
                val range = response.header("Content-Range").orEmpty()
                // "bytes <first>-<last>/<total>": it must start where we asked.
                val first = range.substringAfter("bytes ", "").substringBefore('-').trim().toLongOrNull()
                if (first != start) throw IOException("range starts at $first, asked $start")
                val total = range.substringAfterLast('/').trim().toLongOrNull() ?: -1
                val body = response.body ?: throw IOException("no body")
                // Never more than asked, even from a server that sends more.
                val want = endInclusive - start + 1
                val bytes = body.byteStream().use { input ->
                    val out = java.io.ByteArrayOutputStream(want.toInt())
                    val buf = ByteArray(16 * 1024)
                    var left = want
                    while (left > 0) {
                        val n = input.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
                        if (n < 0) break
                        out.write(buf, 0, n)
                        left -= n
                    }
                    out.toByteArray()
                }
                return RangedVideoReader.RangeAnswer(bytes, total)
            }
        }
    }
}

/** The block cache and budget behind [RangedVideoSource]; plain Kotlin, so a JVM test can drive it. */
class RangedVideoReader(
    private val fetchRange: (start: Long, endInclusive: Long) -> RangeAnswer,
    private val budget: Long = BUDGET,
    private val active: () -> Boolean = { true },
) {

    /** One ranged answer: its bytes and the file's whole size from `Content-Range`. */
    class RangeAnswer(val bytes: ByteArray, val total: Long)

    private val blocks = object : LinkedHashMap<Long, ByteArray>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, ByteArray>?) = size > MAX_BLOCKS
    }
    private var total = -1L

    /** Bytes asked of the network so far. */
    var bytesRead = 0L
        private set

    @Synchronized
    fun size(): Long {
        if (total < 0) block(0)
        return total
    }

    @Synchronized
    fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size <= 0) return 0
        val end = size()
        if (position >= end) return -1
        var done = 0
        var pos = position
        while (done < size && pos < end) {
            val index = pos / BLOCK
            val data = block(index)
            val inBlock = (pos - index * BLOCK).toInt()
            if (inBlock >= data.size) break
            val n = minOf(size - done, data.size - inBlock)
            System.arraycopy(data, inBlock, buffer, offset + done, n)
            done += n
            pos += n
        }
        return if (done == 0) -1 else done
    }

    @Synchronized
    fun close() {
        blocks.clear()
    }

    private fun block(index: Long): ByteArray {
        blocks[index]?.let { return it }
        if (!active()) throw IOException("cancelled")
        val start = index * BLOCK
        // Read a few blocks at once, never past the file's end.
        var last = start + BLOCK * READ_BLOCKS - 1
        if (total > 0) last = minOf(last, total - 1)
        if (bytesRead + (last - start + 1) > budget) throw IOException("video still over its ${budget / 1000} KB budget")
        val answer = fetchRange(start, last)
        bytesRead += answer.bytes.size
        if (answer.total <= 0) throw IOException("no Content-Range")
        total = answer.total
        // Only whole blocks, or the file's last one, are kept: a short reply
        // (a server that caps its answers) must not read as the end of the file.
        var i = 0
        var at = 0
        while (at < answer.bytes.size) {
            val n = minOf(BLOCK.toInt(), answer.bytes.size - at)
            val blockEnd = start + at + n
            if (n < BLOCK && blockEnd < total) break
            blocks[index + i] = answer.bytes.copyOfRange(at, at + n)
            at += n
            i++
        }
        return blocks[index] ?: throw IOException("short range at $start")
    }

    companion object {
        /** A still needs the header, the index and one key frame: a few hundred KB on a normal clip. */
        const val BUDGET = 3_000_000L
        const val BLOCK = 64L * 1024
        /** Blocks asked per request: the retriever reads a run of them, then jumps. */
        const val READ_BLOCKS = 4
        private const val MAX_BLOCKS = 64
    }
}
