package com.nostrvault.ui.screens

import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import com.nostrvault.service.readsForeignUri
import com.nostrvault.ui.screens.compose.PastedMediaUrl
import java.io.File

/** Attaches what is on the clipboard: a picture, or a link to one. iOS: ComposeView.handlePasteFromClipboard. */
fun ComposeNoteViewModel.handlePasteFromClipboard() {
    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    val clipData = clipboard?.primaryClip
    if (clipData != null && clipData.itemCount > 0) {
        val item = clipData.getItemAt(0)

        // Try URI first (images copied from gallery)
        item.uri?.let { uri ->
            // Another app may have put it there: never one of our own files.
            if (!context.readsForeignUri(uri)) {
                notificationManager.showError(com.nostrvault.service.FOREIGN_URI_REFUSED)
                return
            }
            if (_attachments.value.size < MAX_ATTACHMENTS) {
                addAttachments(listOf(uri))
                return
            }
        }

        // Try text (could be a media URL)
        item.text?.toString()?.trim()?.let { text ->
            if (text.startsWith("http://") || text.startsWith("https://")) {
                // Check if it's a media URL
                val ext = text.substringAfterLast('.', "").lowercase()
                val isMediaUrl = ext in listOf("jpg", "jpeg", "png", "gif", "webp", "mp4", "mov", "webm")
                if (isMediaUrl && _attachments.value.size < MAX_ATTACHMENTS) {
                    // Download and add as attachment
                    downloadAndAttachUrl(text)
                    return
                }
            }
            _error.value = "Clipboard does not contain an image or media URL"
        }
    } else {
        _error.value = "Clipboard is empty"
    }
}

private fun ComposeNoteViewModel.downloadAndAttachUrl(url: String) = fetchThen({ "Failed to download media from URL: ${it.message}" }) {
    val tempFile = File.createTempFile("clipboard_", ".tmp", context.cacheDir)
    val mimeType = try {
        PastedMediaUrl.download(url, tempFile)
    } catch (e: Exception) {
        tempFile.delete()
        throw e
    };
    { attach(listOf(Attachment(uri = Uri.fromFile(tempFile), mimeType = mimeType, isVideo = mimeType.startsWith("video/")))) }
}
