package com.nostrvault.ui.screens.dm

import android.content.ClipboardManager
import android.content.Context
import android.net.Uri

/** The first photo on the clipboard, or null when it holds none. */
internal fun clipboardPhoto(context: Context): Uri? {
    val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip ?: return null
    val uris = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
    return DMPastedImage.firstPhoto(uris) { context.contentResolver.getType(it) }
}
