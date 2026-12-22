package com.nostrvault.ui.screens.compose.meme

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.nostrvault.data.gif.NostrBuildGifs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.ByteArrayOutputStream
import java.util.concurrent.TimeUnit

/** What the editor writes on: a still picture, or every frame of a GIF. */
sealed class MemePicture {
    abstract val width: Int
    abstract val height: Int

    class Still(val bitmap: Bitmap) : MemePicture() {
        override val width get() = bitmap.width
        override val height get() = bitmap.height
    }

    class Animated(val gif: GifFrames) : MemePicture() {
        override val width get() = gif.width
        override val height get() = gif.height

        /** Frame [index] as a bitmap, for the editor's preview. */
        fun bitmap(index: Int): Bitmap =
            Bitmap.createBitmap(gif.frames[index.coerceIn(0, gif.frames.lastIndex)], gif.width, gif.height, Bitmap.Config.ARGB_8888)
    }

    companion object {
        /** Longest side of a still meme; Imgflip templates are smaller. */
        const val STILL_MAX_SIDE = 1600
        private const val MAX_BYTES = 25 * 1024 * 1024
        const val LOAD_FAILED = "Couldn't download that picture. Try again or pick another."
        const val NOT_A_PICTURE = "That picture couldn't be opened. Pick another."

        private val client = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .build()

        /**
         * Downloads [template]. A GIF from the GIF search keeps all its frames
         * (a GIF with only one frame, or a WebP, is a still); a template is a
         * still at most [STILL_MAX_SIDE] on its long side.
         */
        suspend fun load(template: MemeTemplate): MemePicture = withContext(Dispatchers.IO) {
            val bytes = if (template.isGif) NostrBuildGifs.download(template.imageUrl).first else download(template.imageUrl)
            fromBytes(bytes)
        }

        fun fromBytes(bytes: ByteArray): MemePicture {
            if (GifFrames.isGif(bytes)) {
                val gif = runCatching { GifFrames.decode(bytes, maxSide = MemeExporter.GIF_MAX_SIDE) }.getOrNull()
                if (gif != null && gif.frames.size > 1) return Animated(gif)
            }
            return Still(decodeStill(bytes))
        }

        private fun decodeStill(bytes: ByteArray): Bitmap {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw java.io.IOException(NOT_A_PICTURE)
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= STILL_MAX_SIDE) sample *= 2
            val opts = BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
                ?: throw java.io.IOException(NOT_A_PICTURE)
            val long = maxOf(decoded.width, decoded.height)
            if (long <= STILL_MAX_SIDE) return decoded
            val scale = STILL_MAX_SIDE.toFloat() / long
            return Bitmap.createScaledBitmap(
                decoded, maxOf(1, (decoded.width * scale).toInt()), maxOf(1, (decoded.height * scale).toInt()), true,
            ).also { if (it !== decoded) decoded.recycle() }
        }

        private fun download(url: String): ByteArray {
            client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
                if (!resp.isSuccessful) throw java.io.IOException(LOAD_FAILED)
                val body = resp.body ?: throw java.io.IOException(LOAD_FAILED)
                if (body.contentLength() > MAX_BYTES) throw java.io.IOException(LOAD_FAILED)
                val out = ByteArrayOutputStream()
                body.byteStream().use { input ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        if (out.size() > MAX_BYTES) throw java.io.IOException(LOAD_FAILED)
                    }
                }
                return out.toByteArray()
            }
        }
    }
}
