package com.nostrvault.ui.screens.compose.meme

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import com.nostrvault.data.gif.GifCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

/**
 * Turns a finished meme into a file the composer attaches and uploads like a
 * photo: a still meme is a PNG, a GIF meme an animated GIF with the source's
 * frame timing, each caption drawn only on the frames in its show range.
 */
object MemeExporter {
    const val GIF_MAX_SIDE = 480
    const val GIF_MAX_BYTES = 8 * 1024 * 1024
    private const val PNG_PREFIX = "meme-"
    const val FAILED = "Couldn't make the picture. Try again."

    class Result(val file: File, val mimeType: String)

    suspend fun export(painter: MemeCaptionPainter, picture: MemePicture, boxes: List<MemeTextBox>, cacheDir: File): Result =
        withContext(Dispatchers.Default) {
            val shown = boxes.filter { it.hasText }
            when (picture) {
                is MemePicture.Still -> Result(still(painter, picture.bitmap, shown, cacheDir), "image/png")
                is MemePicture.Animated -> Result(gif(painter, picture.gif, shown, cacheDir), "image/gif")
            }
        }

    private fun still(painter: MemeCaptionPainter, source: Bitmap, boxes: List<MemeTextBox>, cacheDir: File): File {
        sweepOldPngs(cacheDir)
        val out = source.copy(Bitmap.Config.ARGB_8888, true) ?: throw java.io.IOException(FAILED)
        val canvas = Canvas(out)
        boxes.forEach { painter.draw(canvas, it, out.width.toFloat(), out.height.toFloat()) }
        // Marked as having alpha so the PNG is written as RGBA: the upload's
        // ImageCompressor keeps an RGBA PNG that fits as it is, instead of
        // re-encoding it as JPEG, which smears the lettering's edges.
        out.setHasAlpha(true)
        val file = File(cacheDir, "$PNG_PREFIX${UUID.randomUUID()}.png")
        file.outputStream().use { if (!out.compress(Bitmap.CompressFormat.PNG, 100, it)) throw java.io.IOException(FAILED) }
        out.recycle()
        return file
    }

    /**
     * The GIF at [GIF_MAX_SIDE] or less. Over [GIF_MAX_BYTES], it is made
     * smaller and tried again; after three tries every other frame goes too.
     */
    private suspend fun gif(painter: MemeCaptionPainter, source: GifFrames, boxes: List<MemeTextBox>, cacheDir: File): File {
        var frames = source
        var scale = minOf(1f, GIF_MAX_SIDE.toFloat() / maxOf(source.width, source.height))
        var bytes: ByteArray
        var tries = 0
        while (true) {
            kotlin.coroutines.coroutineContext.ensureActive()
            bytes = encode(painter, frames, boxes, scale)
            if (bytes.size <= GIF_MAX_BYTES || tries >= 5) break
            tries++
            if (tries <= 3) {
                scale *= maxOf(0.5f, Math.sqrt(GIF_MAX_BYTES.toDouble() / bytes.size).toFloat() * 0.95f)
            } else {
                frames = everyOther(frames)
            }
        }
        val file = GifCache.newFile(cacheDir, "image/gif")
        file.writeBytes(bytes)
        return file
    }

    private fun encode(painter: MemeCaptionPainter, gif: GifFrames, boxes: List<MemeTextBox>, scale: Float): ByteArray {
        val w = maxOf(1, Math.round(gif.width * scale))
        val h = maxOf(1, Math.round(gif.height * scale))
        val total = gif.durationMs.coerceAtLeast(1).toFloat()
        val src = Bitmap.createBitmap(gif.width, gif.height, Bitmap.Config.ARGB_8888)
        val dst = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(dst)
        val filter = Paint(Paint.FILTER_BITMAP_FLAG)
        val from = Rect(0, 0, gif.width, gif.height)
        val to = Rect(0, 0, w, h)
        val pixels = IntArray(w * h)
        try {
            return GifWriter.write(w, h, gif.delaysMs) { i ->
                src.setPixels(gif.frames[i], 0, gif.width, 0, 0, gif.width, gif.height)
                canvas.drawColor(android.graphics.Color.BLACK)
                canvas.drawBitmap(src, from, to, filter)
                val at = gif.startOf(i) / total
                boxes.filter { it.showsAt(at) }.forEach { painter.draw(canvas, it, w.toFloat(), h.toFloat()) }
                dst.getPixels(pixels, 0, w, 0, 0, w, h)
                pixels
            }
        } finally {
            src.recycle(); dst.recycle()
        }
    }

    private fun everyOther(gif: GifFrames): GifFrames {
        if (gif.frames.size < 2) return gif
        val frames = ArrayList<IntArray>()
        val delays = ArrayList<Int>()
        gif.frames.indices.forEach { i ->
            if (i % 2 == 0) { frames.add(gif.frames[i]); delays.add(gif.delaysMs[i]) }
            else delays[delays.lastIndex] = delays.last() + gif.delaysMs[i]
        }
        return GifFrames(gif.width, gif.height, frames, delays)
    }

    /**
     * Still memes left in the cache by earlier composers. The upload makes
     * its own copy, so a day-old one is never still needed.
     */
    private fun sweepOldPngs(cacheDir: File) {
        val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
        cacheDir.listFiles()?.forEach {
            if (it.isFile && it.name.startsWith(PNG_PREFIX) && it.name.endsWith(".png") && it.lastModified() < cutoff) it.delete()
        }
    }
}
