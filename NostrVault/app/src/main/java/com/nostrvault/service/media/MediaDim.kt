package com.nostrvault.service.media

import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import androidx.exifinterface.media.ExifInterface
import java.io.File

/**
 * The `dim` a sent photo or video carries (NIP-92 imeta in a group kind 9, the `dim` tag of a NIP-17
 * kind 15), as it is shown: a phone's portrait clip is stored landscape with a quarter turn, so its
 * dim is height x width. Apple twin: Models/MediaDim.swift (#3380).
 */
object MediaDim {
    /** [w] x [h] as shown: turned on its side when [degrees] is a quarter turn. Null when unknown. */
    fun turned(w: Int, h: Int, degrees: Int): Pair<Int, Int>? = when {
        w <= 0 || h <= 0 -> null
        degrees % 180 != 0 -> h to w
        else -> w to h
    }

    /** "WxH" for a tag, or null. */
    fun tag(size: Pair<Int, Int>?): String? = size?.let { "${it.first}x${it.second}" }

    /** A photo's size after its EXIF turn, or null when it can't be read. */
    fun ofPhoto(file: File): Pair<Int, Int>? = runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        turned(bounds.outWidth, bounds.outHeight, ExifInterface(file).rotationDegrees)
    }.getOrNull()

    /** A photo's size from its bytes after its EXIF turn, or null when it can't be read. */
    fun ofPhoto(bytes: ByteArray): Pair<Int, Int>? = runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        turned(bounds.outWidth, bounds.outHeight, ExifInterface(bytes.inputStream()).rotationDegrees)
    }.getOrNull()

    /** A video's size after its rotation, or null when it can't be read. */
    fun ofVideo(file: File): Pair<Int, Int>? = runCatching {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(file.path)
            fun n(key: Int) = r.extractMetadata(key)?.toIntOrNull() ?: 0
            turned(
                n(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH), n(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT),
                n(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION),
            )
        } finally {
            r.release()
        }
    }.getOrNull()
}
