package com.nostrvault.service

import android.content.Context
import android.graphics.Bitmap
import android.util.Log
import androidx.core.graphics.drawable.toBitmap
import coil.ImageLoader
import coil.request.ImageRequest

/** Load the sender's avatar into a software bitmap via Coil; null on any failure. */
internal suspend fun loadNotificationAvatar(context: Context, imageLoader: ImageLoader, url: String?): Bitmap? {
    if (url.isNullOrBlank()) return null
    return try {
        val request = ImageRequest.Builder(context)
            .data(url)
            .allowHardware(false) // notifications need a software bitmap
            .size(128)
            .build()
        imageLoader.execute(request).drawable?.toBitmap()
    } catch (e: Exception) {
        Log.w("LocalNotif", "avatar load failed: ${e.message}")
        null
    }
}
