package com.nostrvault.service.media

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix

/**
 * [decoded] ready to be written as a JPEG that carries no EXIF and no see-through parts: turned by
 * [rotation] (the tag that said so is dropped), no longer than [longEdge], and on white where it was see-through
 * (JPEG has no alpha and would make it black). Recycles [decoded] when it returns another bitmap.
 */
internal fun uprightForJpeg(decoded: Bitmap, rotation: Int, longEdge: Int): Bitmap {
    val long = maxOf(decoded.width, decoded.height)
    val scale = if (long > longEdge) longEdge.toFloat() / long else 1f
    val matrix = Matrix().apply {
        if (scale != 1f) postScale(scale, scale)
        if (rotation != 0) postRotate(rotation.toFloat())
    }
    val upright = if (scale == 1f && rotation == 0) decoded
    else Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
    if (upright !== decoded) decoded.recycle()
    if (!upright.hasAlpha()) return upright
    val solid = Bitmap.createBitmap(upright.width, upright.height, Bitmap.Config.ARGB_8888)
    solid.eraseColor(Color.WHITE)
    Canvas(solid).drawBitmap(upright, 0f, 0f, null)
    upright.recycle()
    return solid
}
